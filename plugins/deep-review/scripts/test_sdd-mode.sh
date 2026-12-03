#!/usr/bin/env bash
# Smoke test for sdd-mode.sh: usage and git errors, SDD detection read from the
# base (incl. the opt-out line and the Markdown fence rules it shares with the
# sdd plugin), mode selection, the archive-only checks and the ways around them,
# hand-edited specs, uncommitted and untracked work, path quoting, and that the
# copied opt-out line still matches the sdd plugin's.
# Invoke: bash scripts/test_sdd-mode.sh [<area>...]   (no area: all of them)
#         bash scripts/test_sdd-mode.sh --list        (name the areas)
# Each area builds its own repos, so areas run alone or side by side. On
# Windows, Git Bash starts processes slowly: run the area you changed.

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

ok() { pass=$((pass + 1)); echo "  PASS $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

assert_exit() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3: want exit $1, got $2"; echo "    got: $out"; fi; }

# Exact whole-line match, so SDD_CHANGES=a does not pass on SDD_CHANGES=a,b.
assert_line() {
    case "
$2
" in
        *"
$1
"*) ok "$3" ;;
        *) bad "$3: missing line '$1'"; echo "    got: $2" ;;
    esac
}

assert_no_key() {
    case "
$2" in
        *"
$1="*) bad "$3: unexpected key $1"; echo "    got: $2" ;;
        *) ok "$3" ;;
    esac
}

# Setup steps must not fail quietly: a broken fixture would let weak assertions pass.
must() { "$@" >/dev/null 2>&1 || { echo "  SETUP FAILED: $*" >&2; exit 1; }; }

n=0
# new_repo <sdd|plain>: a repo with one base commit on main, then a feature branch.
new_repo() {
    n=$((n + 1))
    local d="$TEST_TMPDIR/r$n"
    mkdir -p "$d"
    cd "$d" || exit 1
    git init -q -b main . 2>/dev/null || { must git init -q .; must git checkout -q -b main; }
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
    commit_all base
    must git checkout -q -b feature
}

run() { out="$(bash "$SCRIPT" "$@" 2>&1)"; code=$?; }
# stdout only, to check nothing but KEY=value lines lands there
run_stdout() { out="$(bash "$SCRIPT" "$@" 2>/dev/null)"; code=$?; }
commit_all() { must git add -A; must git commit -qm "$1"; }
# on_base <cmd...>: run a setup command on main and bring feature up to date
on_base() { must git checkout -q main; "$@"; must git checkout -q feature; must git merge -q --ff-only main; }

# Syntax, usage and git errors, and the opt-out line copy.
area_usage() {
    echo "== syntax, usage and git errors"
    bash -n "$SCRIPT"; code=$?; out=""; assert_exit 0 "$code" "bash -n"
    new_repo plain
    run; assert_exit 2 "$code" "no --base is a usage error"
    run --base; assert_exit 2 "$code" "--base with no value is a usage error"
    run --base main --mode; assert_exit 2 "$code" "--mode with no value is a usage error"
    run --base main --mode weird; assert_exit 2 "$code" "unknown mode is a usage error"
    run --base main --frob; assert_exit 2 "$code" "unknown flag is a usage error"
    run --base no-such-ref; assert_exit 1 "$code" "unknown base fails"
    must git checkout -q --orphan other
    must git rm -rq --cached .
    echo x > other.txt && commit_all orphan
    run --base main; assert_exit 1 "$code" "no merge base fails instead of guessing"
    (cd "$TEST_TMPDIR" && bash "$SCRIPT" --base main >/dev/null 2>&1); assert_exit 1 $? "outside a repository fails"

    echo "== the copied opt-out line matches the sdd plugin's"
    SDD_LINE_FILE="$SCRIPT_DIR/../../sdd/scripts/optout-line.txt"
    if [ -f "$SDD_LINE_FILE" ]; then
        want="$(tr -d '\r' < "$SDD_LINE_FILE")"
        got="$(sed -n 's/^OPTOUT_LINE="\(.*\)"$/\1/p' "$SCRIPT")"
        if [ "$want" = "$got" ]; then ok "opt-out line in sync"; else bad "opt-out line drifted: '$got' vs '$want'"; fi
    elif [ "${SDD_MODE_ALLOW_NO_SDD:-}" = 1 ]; then
        echo "  SKIP sdd plugin not next to this one (SDD_MODE_ALLOW_NO_SDD=1)"
    else
        bad "plugins/sdd/scripts/optout-line.txt not found; set SDD_MODE_ALLOW_NO_SDD=1 to skip outside this repo"
    fi
}

# Whether the repo is SDD, read from the base.
area_detection() {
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

    echo "== a PR cannot make its own repo SDD"
    new_repo plain
    mkdir -p .claude openspec/changes/add-x
    echo workflow > .claude/sdd-workflow.md
    echo t > openspec/changes/add-x/proposal.md
    echo two > src/app.txt && commit_all "self-declared sdd"
    run --base main
    assert_line "SDD_REPO=false" "$out" "SDD-ness comes from the base"
    assert_line "SDD_MODE=general" "$out" "so the PR gets the general review"

    echo "== openspec without the workflow file, even with a change"
    new_repo sdd
    on_base sh -c 'git rm -q .claude/sdd-workflow.md && git commit -qm noworkflow'
    mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md && commit_all change
    run --base main
    assert_line "SDD_REPO_REASON=no-workflow" "$out" "reason no-workflow"
    assert_line "SDD_MODE=general" "$out" "no-workflow overrides the change"

    echo "== opted out on the base"
    new_repo sdd
    on_base sh -c 'printf "# repo\n\nThis repository doesn'"'"'t use spec-driven development (sdd).  \r\n" > CLAUDE.md && git commit -qam optout'
    mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md && commit_all change
    run --base main
    assert_line "SDD_REPO_REASON=opted-out" "$out" "opt-out line honored (trailing space + CR)"
    assert_line "SDD_MODE=general" "$out" "opted out runs general"

    echo "== a PR cannot opt itself out"
    new_repo sdd
    printf '# repo\nThis repository doesn'"'"'t use spec-driven development (sdd).\n' > CLAUDE.md
    mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md && commit_all "self opt-out"
    run --base main
    assert_line "SDD_REPO=true" "$out" "opt-out read from the base"
}

# The opt-out line and the Markdown fence rules shared with sdd-optout.sh.
area_optout() {
    # optout_case <label> <CLAUDE.md text> <want SDD_REPO>
    optout_case() {
        new_repo sdd
        printf '%s' "$2" > "$TEST_TMPDIR/claude.txt"
        on_base sh -c "cp '$TEST_TMPDIR/claude.txt' CLAUDE.md && git commit -qam claude"
        mkdir -p openspec/changes/add-x && echo t > openspec/changes/add-x/proposal.md && commit_all change
        run --base main
        assert_line "SDD_REPO=$3" "$out" "$1"
    }
    L="This repository doesn't use spec-driven development (sdd)."
    # md <line>...: the CLAUDE.md text, one argument per line, so indentation
    # here never leaks into the file.
    md() { printf '%s
' "$@"; }
    echo "== opt-out fence rules match sdd-optout.sh"
    optout_case "plain line opts out (control)" "$(md '# repo' "$L")" false
    optout_case "backtick fence hides it" "$(md '```' "$L" '```')" true
    optout_case "tilde fence hides it" "$(md '~~~' "$L" '~~~')" true
    optout_case "3-space-indented fence hides it" "$(md '   ```' "$L" '   ```')" true
    optout_case "4-space indent is not a fence" "$(md '    ```' "$L")" false
    optout_case "~~~ does not close a backtick fence" "$(md '```' '~~~' "$L" '```')" true
    optout_case "a shorter fence does not close a longer one" "$(md '````' '```' "$L" '````')" true
    optout_case "a fence line with an info string does not close" "$(md '```' '```sh' "$L" '```')" true
    optout_case "line after a closed fence counts" "$(md '```sh' 'code' '```' "$L")" false
    optout_case "unclosed fence hides it" "$(md '```' "$L")" true
    optout_case "quoted line does not count" "$(md "> $L")" true
    optout_case "near miss does not count" "$(md "This repository doesn't use spec-driven development.")" true
}

# Active changes, mode selection, diff inputs, hand-edited specs.
area_changes() {
    echo "== SDD change with code"
    new_repo sdd
    mkdir -p openspec/changes/add-login && echo t > openspec/changes/add-login/tasks.md
    echo two > src/app.txt && commit_all change
    run_stdout --base main
    assert_exit 0 "$code" "exit 0"
    assert_line "SDD_MODE=sdd" "$out" "sdd mode"
    assert_line "SDD_MODE_SOURCE=auto" "$out" "source auto"
    assert_line "SDD_CHANGES=add-login" "$out" "names the change"
    assert_line "SDD_SPECS_EDITED=false" "$out" "specs untouched"
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not an archive"
    assert_no_key "SDD_REPO_REASON" "$out" "no repo reason when sdd"
    assert_no_key "SDD_ARCHIVED" "$out" "nothing archived"
    if printf '%s\n' "$out" | grep -qv '^SDD_[A-Z_]*='; then bad "stdout holds only KEY=value lines"; else ok "stdout holds only KEY=value lines"; fi
    run --base main --mode auto
    assert_line "SDD_MODE_SOURCE=auto" "$out" "explicit auto keeps source auto"
    run --base main --mode general
    assert_line "SDD_MODE=general" "$out" "mode:general overrides"
    assert_line "SDD_CHANGES=add-login" "$out" "and still reports the change"
    assert_line "SDD_REPO=true" "$out" "and the repo"
    run --base refs/heads/main
    assert_line "SDD_MODE=sdd" "$out" "full ref as base"
    (cd src && bash "$SCRIPT" --base main 2>&1) | grep -qx "SDD_CHANGES=add-login" && ok "runs from a subdirectory" || bad "runs from a subdirectory"

    echo "== two changes"
    new_repo sdd
    mkdir -p openspec/changes/a openspec/changes/b
    echo t > openspec/changes/a/tasks.md && echo t > openspec/changes/b/tasks.md
    commit_all two
    run --base main
    assert_line "SDD_CHANGES=a,b" "$out" "both listed"

    echo "== base moved on after branching"
    new_repo sdd
    mkdir -p openspec/changes/add-login && echo t > openspec/changes/add-login/tasks.md && commit_all change
    must git checkout -q main
    echo other > src/other.txt && commit_all "main moved"
    must git checkout -q feature
    run --base main
    assert_line "SDD_MODE=sdd" "$out" "three-dot diff ignores the base's own commits"
    assert_line "SDD_CHANGES=add-login" "$out" "only the branch's change"

    echo "== uncommitted and untracked work"
    new_repo sdd
    echo two > src/app.txt && commit_all code
    mkdir -p openspec/changes/wip && echo t > openspec/changes/wip/proposal.md
    run --base main
    assert_no_key "SDD_CHANGES" "$out" "untracked change folder is ignored (the review never sees it)"
    assert_line "SDD_MODE=general" "$out" "so the mode is general"
    must git add openspec/changes/wip
    run --base main
    assert_line "SDD_CHANGES=wip" "$out" "staged change folder counts"
    assert_line "SDD_MODE=sdd" "$out" "sdd mode"

    echo "== non-ASCII change name"
    new_repo sdd
    mkdir -p "openspec/changes/café" && echo t > "openspec/changes/café/tasks.md"
    commit_all unicode
    run --base main
    assert_line "SDD_CHANGES=café" "$out" "unquoted name"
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
    commit_all handedit
    run --base main
    assert_line "SDD_SPECS_EDITED=true" "$out" "hand edit flagged"
    assert_line "SDD_MODE=sdd" "$out" "spec-only diff -> sdd"
    assert_no_key "SDD_CHANGES" "$out" "with no change"
}

# The archive-only checks and the ways around them.
area_archive() {
    # archive_setup [<change-name>]: main holds an active change with one open
    # task; feature archives it with a dated folder and merges a requirement.
    archive_setup() {
        local c="${1:-add-login}"
        new_repo sdd
        must git checkout -q main
        mkdir -p "openspec/changes/$c"
        printf -- '- [x] 1.1 done\n- [ ] 1.2 open — not done: later\n' > "openspec/changes/$c/tasks.md"
        echo p > "openspec/changes/$c/proposal.md"
        commit_all "change merged"
        must git checkout -q feature
        must git merge -q --ff-only main
        ARCH="2026-12-01-$c"
        case "$c" in 20[0-9][0-9]-*) ARCH="$c" ;; esac
        mkdir -p "openspec/changes/archive/$ARCH"
        must git mv "openspec/changes/$c/tasks.md" "openspec/changes/archive/$ARCH/tasks.md"
        must git mv "openspec/changes/$c/proposal.md" "openspec/changes/archive/$ARCH/proposal.md"
        echo "### Requirement: logout" >> openspec/specs/auth/spec.md
    }

    echo "== clean archive-only PR"
    archive_setup
    commit_all archive
    run --base main
    assert_line "SDD_MODE=archive" "$out" "archive mode"
    assert_line "SDD_ARCHIVE_ONLY=true" "$out" "archive only"
    assert_line "SDD_ARCHIVED=2026-12-01-add-login" "$out" "names the archive folder"
    assert_line "SDD_SPECS_EDITED=false" "$out" "spec edits by an archive are not hand edits"
    assert_no_key "SDD_CHANGES" "$out" "archived change is not active"
    assert_no_key "SDD_ARCHIVE_NOTE" "$out" "no note"
    run --base main --mode sdd
    assert_line "SDD_MODE=archive" "$out" "forced sdd still short-circuits an archive"
    run --base main --mode general
    assert_line "SDD_MODE=general" "$out" "mode:general still wins"

    echo "== change name that starts with a date"
    archive_setup 2026-01-01-foo
    commit_all archive
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=true" "$out" "whole folder name tried first"

    echo "== archive that ticks a task"
    archive_setup
    sed 's/- \[ \] 1.2/- [x] 1.2/' "openspec/changes/archive/$ARCH/tasks.md" > t.tmp
    mv t.tmp "openspec/changes/archive/$ARCH/tasks.md"
    commit_all "archive + tick"
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "ticked task is not mechanical"
    assert_line "SDD_ARCHIVE_NOTE=changed:add-login" "$out" "names the change"
    assert_line "SDD_MODE=sdd" "$out" "falls back to sdd review"
    assert_line "SDD_SPECS_EDITED=false" "$out" "the archive's spec merge is not called a hand edit"

    echo "== archive that swaps a tick (same count)"
    archive_setup
    printf -- '- [ ] 1.1 done\n- [x] 1.2 open — not done: later\n' > "openspec/changes/archive/$ARCH/tasks.md"
    commit_all "swap"
    run --base main
    assert_line "SDD_ARCHIVE_NOTE=changed:add-login" "$out" "any edit to the moved folder is caught"

    echo "== archive with code"
    archive_setup
    echo two > src/app.txt
    commit_all "archive + code"
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "code outside openspec is not archive-only"
    assert_no_key "SDD_ARCHIVE_NOTE" "$out" "no archive note when code is present"
    assert_line "SDD_SPECS_EDITED=false" "$out" "still not a hand edit"
    assert_line "SDD_MODE=general" "$out" "no active change and code -> general"

    echo "== archive inside a change PR"
    archive_setup
    mkdir -p openspec/changes/next && echo t > openspec/changes/next/tasks.md
    commit_all "archive + new change"
    run --base main
    assert_line "SDD_CHANGES=next" "$out" "names the active change"
    assert_line "SDD_ARCHIVED=2026-12-01-add-login" "$out" "and the archive"
    assert_line "SDD_MODE=sdd" "$out" "sdd review"
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"

    echo "== archive with uncommitted work"
    archive_setup
    commit_all archive
    echo more >> openspec/specs/auth/spec.md
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "uncommitted edits are not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=uncommitted:working-tree" "$out" "says why"

    echo "== bypass: spec rewrite plus a touch of archive/.gitkeep"
    new_repo sdd
    echo "### Requirement: anything" > openspec/specs/auth/spec.md
    echo x > openspec/changes/archive/.gitkeep
    commit_all bypass
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_SPECS_EDITED=true" "$out" "reported as a hand edit"
    assert_line "SDD_MODE=sdd" "$out" "sdd review"

    echo "== bypass: archive folder with no tasks.md that archives nothing"
    new_repo sdd
    mkdir -p openspec/changes/archive/2026-12-01-ghost && echo p > openspec/changes/archive/2026-12-01-ghost/proposal.md
    echo "### Requirement: anything" > openspec/specs/auth/spec.md
    commit_all ghost
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=not-active:2026-12-01-ghost" "$out" "names the folder"

    echo "== bypass: edit an already-archived folder"
    archive_setup
    commit_all archive
    on_base true
    must git checkout -q main
    must git merge -q --ff-only feature
    must git checkout -q -b feature2
    echo "### Requirement: sneaky" > openspec/specs/auth/spec.md
    echo extra >> "openspec/changes/archive/$ARCH/proposal.md"
    commit_all sneaky
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_no_key "SDD_ARCHIVED" "$out" "nothing newly archived"
    assert_line "SDD_SPECS_EDITED=true" "$out" "the spec edit is a hand edit"

    echo "== bypass: archive that leaves the change in place"
    archive_setup
    # Put the change back next to its archived copy: a copy, not a move.
    must git checkout -q HEAD -- openspec/changes/add-login
    commit_all "copy not move"
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "a copy is not an archive"
    assert_line "SDD_ARCHIVE_NOTE=not-moved:add-login" "$out" "names the change"
}

AREAS="usage detection optout changes archive"

if [ "${1:-}" = --list ]; then
    for a in $AREAS; do echo "$a"; done
    exit 0
fi
selected="${*:-$AREAS}"
for a in $selected; do
    case " $AREAS " in
        *" $a "*) ;;
        *) echo "unknown area: $a (known: $AREAS)" >&2; exit 2 ;;
    esac
done
for a in $selected; do
    echo "### area: $a"
    start=$(date +%s)
    "area_$a"
    echo "### area $a took $(( $(date +%s) - start ))s"
done

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
