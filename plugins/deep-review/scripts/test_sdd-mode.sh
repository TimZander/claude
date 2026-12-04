#!/usr/bin/env bash
# Smoke test for sdd-mode.sh: usage and git errors, SDD detection read from the
# base (incl. the opt-out line, a symlinked CLAUDE.md, and the Markdown fence
# rules it shares with the sdd plugin's sdd-optout.sh, checked against that
# script itself), mode selection, change completeness, unsafe names, the archive
# checks and the ways around them, hand-edited specs, uncommitted and untracked
# work, path quoting, a remote-tracking base ref (the form deep-review passes,
# and the one Git Bash used to mangle), and that the copied opt-out line still
# matches the sdd plugin's.
#
# Invoke: bash scripts/test_sdd-mode.sh [<area>...]   (no area: all of them)
#         bash scripts/test_sdd-mode.sh --list        (name the areas)
# Each area builds its own repos, so areas run alone or side by side. On
# Windows, Git Bash starts processes slowly: run the area you changed.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/sdd-mode.sh"
SDD_SCRIPTS="$SCRIPT_DIR/../../sdd/scripts"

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
on_base() { must git checkout -q main; must "$@"; must git checkout -q feature; must git merge -q --ff-only main; }
# make_change <name>: a complete change folder (proposal, tasks, one spec delta)
make_change() {
    mkdir -p "openspec/changes/$1/specs/auth"
    echo "p $1" > "openspec/changes/$1/proposal.md"
    printf -- '- [x] 1.1 done\n- [ ] 1.2 open — not done: later\n' > "openspec/changes/$1/tasks.md"
    echo "## ADDED Requirements" > "openspec/changes/$1/specs/auth/spec.md"
}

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
    run -h; assert_exit 2 "$code" "-h prints usage"
    run --base no-such-ref; assert_exit 1 "$code" "unknown base fails"
    run_stdout --base no-such-ref
    if [ -z "$out" ]; then ok "nothing on stdout when it fails"; else bad "stdout on failure: $out"; fi
    run --base 'main^{tree}'; assert_exit 1 "$code" "a base that is not a commit fails"
    must git checkout -q --orphan other
    must git rm -rq --cached .
    echo x > other.txt && commit_all orphan
    run --base main; assert_exit 1 "$code" "no merge base fails instead of guessing"
    (cd "$TEST_TMPDIR" && bash "$SCRIPT" --base main >/dev/null 2>&1); assert_exit 1 $? "outside a repository fails"

    echo "== the copied opt-out line matches the sdd plugin's"
    if [ -f "$SDD_SCRIPTS/optout-line.txt" ]; then
        want="$(tr -d '\r' < "$SDD_SCRIPTS/optout-line.txt")"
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
    mkdir -p .claude && echo workflow > .claude/sdd-workflow.md
    make_change add-x
    echo two > src/app.txt && commit_all "self-declared sdd"
    run --base main
    assert_line "SDD_REPO=false" "$out" "SDD-ness comes from the base"
    assert_line "SDD_REPO_REASON=no-openspec" "$out" "reason from the base"
    assert_line "SDD_MODE=general" "$out" "so the PR gets the general review"

    echo "== openspec without the workflow file; the PR adds it"
    new_repo sdd
    on_base sh -c 'git rm -q .claude/sdd-workflow.md && git commit -qm noworkflow'
    mkdir -p .claude && echo workflow > .claude/sdd-workflow.md
    make_change add-x && commit_all change
    run --base main
    assert_line "SDD_REPO_REASON=no-workflow" "$out" "reason no-workflow"
    assert_line "SDD_MODE=general" "$out" "no-workflow overrides the change"

    echo "== opted out on the base; the PR removes the line"
    new_repo sdd
    on_base sh -c 'printf "# repo\n\nThis repository doesn'"'"'t use spec-driven development (sdd).  \r\n" > CLAUDE.md && git commit -qam optout'
    echo "# repo" > CLAUDE.md
    make_change add-x && commit_all change
    run --base main
    assert_line "SDD_REPO_REASON=opted-out" "$out" "opt-out line honored (trailing space + CR)"
    assert_line "SDD_MODE=general" "$out" "opted out runs general"
    run --base main --mode sdd
    assert_line "SDD_MODE=sdd" "$out" "forced sdd in an opted-out repo"

    echo "== a PR cannot opt itself out"
    new_repo sdd
    printf '# repo\nThis repository doesn'"'"'t use spec-driven development (sdd).\n' > CLAUDE.md
    make_change add-x && commit_all "self opt-out"
    run --base main
    assert_line "SDD_REPO=true" "$out" "opt-out read from the base"

    echo "== no CLAUDE.md on the base"
    new_repo sdd
    on_base sh -c 'git rm -q CLAUDE.md && git commit -qm noclaude'
    make_change add-x && commit_all change
    run --base main
    assert_line "SDD_REPO=true" "$out" "missing CLAUDE.md is not an opt-out"

    echo "== CLAUDE.md linking to a file with the opt-out line"
    new_repo sdd
    if (cd "$TEST_TMPDIR" && ln -s x lnk 2>/dev/null && [ -L lnk ]); then
        rm -f "$TEST_TMPDIR/lnk"
        on_base sh -c 'printf "This repository doesn'"'"'t use spec-driven development (sdd).\n" > AGENTS.md && rm CLAUDE.md && ln -s AGENTS.md CLAUDE.md && git add -A && git commit -qm link'
        make_change add-x && commit_all change
        run --base main
        assert_line "SDD_REPO_REASON=opted-out" "$out" "symlink followed"
    else
        rm -f "$TEST_TMPDIR/lnk"
        echo "  SKIP ln -s makes no real links here"
    fi
}

# The opt-out line and the Markdown fence rules, checked against sdd-optout.sh.
area_optout() {
    L="This repository doesn't use spec-driven development (sdd)."
    # md <line>...: the CLAUDE.md text, one argument per line, so indentation
    # here never leaks into the file.
    md() { printf '%s\n' "$@"; }
    # optout_case <label> <CLAUDE.md text> <want SDD_REPO>
    optout_case() {
        new_repo sdd
        printf '%s' "$2" > "$TEST_TMPDIR/claude.txt"
        on_base sh -c "cp '$TEST_TMPDIR/claude.txt' CLAUDE.md && git commit -qam claude"
        make_change add-x && commit_all change
        run --base main
        assert_line "SDD_REPO=$3" "$out" "$1"
        parity "$1" "$2" "$3"
    }
    # parity <label> <text> <want SDD_REPO>: sdd-optout.sh must agree. It says
    # "already opted out" exactly when it sees the line, so it agrees when that
    # happens iff we said SDD_REPO=false. It refuses a file ending inside a fence.
    parity() {
        [ -f "$SDD_SCRIPTS/sdd-optout.sh" ] || { echo "  SKIP parity: sdd-optout.sh not found"; return; }
        new_repo plain
        printf '%s' "$2" > CLAUDE.md && commit_all claude
        local o seen=no
        o="$(bash "$SDD_SCRIPTS/sdd-optout.sh" --repo . 2>&1)"
        case "$o" in
            *"unclosed code fence"*) ok "parity skipped (sdd-optout refuses an open fence): $1"; return ;;
            *"already opted out"*) seen=yes ;;
        esac
        if { [ "$seen" = yes ] && [ "$3" = false ]; } || { [ "$seen" = no ] && [ "$3" = true ]; }; then
            ok "sdd-optout.sh agrees: $1"
        else
            bad "sdd-optout.sh disagrees: $1"; echo "    got: $o"
        fi
    }
    echo "== opt-out fence rules match sdd-optout.sh"
    optout_case "plain line opts out (control)" "$(md '# repo' "$L")" false
    optout_case "backtick fence hides it" "$(md '```' "$L" '```')" true
    optout_case "tilde fence hides it" "$(md '~~~' "$L" '~~~')" true
    optout_case "3-space-indented fence hides it" "$(md '   ```' "$L" '   ```')" true
    optout_case "closing fence indented differently" "$(md '```' "$L" '  ```')" true
    optout_case "4-space indent is not a fence" "$(md '    ```' "$L")" false
    optout_case "~~~ does not close a backtick fence" "$(md '```' '~~~' "$L" '```')" true
    optout_case "a shorter fence does not close a longer one" "$(md '````' '```' "$L" '````')" true
    optout_case "a longer fence closes a shorter one" "$(md '```' 'x' '````' "$L")" false
    optout_case "a fence line with an info string does not close" "$(md '```' '```sh' "$L" '```')" true
    optout_case "a backtick in a backtick info string is not a fence" "$(md '```a`b' "$L")" false
    optout_case "a backtick in a tilde info string is fine" "$(md '~~~a`b' "$L" '~~~')" true
    optout_case "line after a closed fence counts" "$(md '```sh' 'code' '```' "$L")" false
    optout_case "unclosed fence hides it" "$(md '```' "$L")" true
    optout_case "quoted line does not count" "$(md "> $L")" true
    optout_case "near miss does not count" "$(md "This repository doesn't use spec-driven development.")" true
}

# Active changes, completeness, mode selection, diff inputs, hand-edited specs.
area_changes() {
    echo "== SDD change with code"
    new_repo sdd
    make_change add-login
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
    assert_no_key "SDD_INCOMPLETE" "$out" "complete change"
    if printf '%s\n' "$out" | grep -qv '^SDD_[A-Z_]*='; then bad "stdout holds only KEY=value lines"; else ok "stdout holds only KEY=value lines"; fi
    run --base main --mode auto
    assert_line "SDD_MODE_SOURCE=auto" "$out" "explicit auto keeps source auto"
    run --base main --mode general
    assert_line "SDD_MODE=general" "$out" "mode:general overrides"
    assert_line "SDD_MODE_SOURCE=argument" "$out" "source argument"
    assert_line "SDD_CHANGES=add-login" "$out" "and still reports the change"
    assert_line "SDD_REPO=true" "$out" "and the repo"
    run --base refs/heads/main
    assert_line "SDD_MODE=sdd" "$out" "full ref as base"
    (cd src && bash "$SCRIPT" --base main 2>&1) | grep -qx "SDD_CHANGES=add-login" && ok "runs from a subdirectory" || bad "runs from a subdirectory"

    echo "== a stub change folder does not earn the SDD review"
    new_repo sdd
    mkdir -p openspec/changes/stub && echo t > openspec/changes/stub/x.md
    echo two > src/app.txt && commit_all stub
    run --base main
    assert_line "SDD_INCOMPLETE=stub" "$out" "named incomplete"
    assert_line "SDD_MODE=general" "$out" "general review"
    assert_line "SDD_MODE_NOTE=incomplete-change" "$out" "and says why"

    echo "== two changes"
    new_repo sdd
    make_change a && make_change b && commit_all two
    run --base main
    assert_line "SDD_CHANGES=a,b" "$out" "both listed"

    echo "== unsafe change names fall back to the general review"
    new_repo sdd
    make_change '[n]' && commit_all glob
    run --base main
    assert_line "SDD_MODE=general" "$out" "glob name -> general"
    assert_line "SDD_MODE_NOTE=unsafe-name" "$out" "and says why"
    new_repo sdd
    make_change 'a,b' && commit_all comma
    run --base main
    assert_line "SDD_MODE_NOTE=unsafe-name" "$out" "comma name -> unsafe"
    new_repo sdd
    make_change "it's" && commit_all quote
    run --base main
    assert_line "SDD_MODE_NOTE=unsafe-name" "$out" "quote name -> unsafe"

    echo "== base moved on after branching"
    new_repo sdd
    make_change add-login && commit_all change
    must git checkout -q main
    echo other > src/other.txt && commit_all "main moved"
    must git checkout -q feature
    run --base main
    assert_line "SDD_MODE=sdd" "$out" "three-dot diff ignores the base's own commits"
    assert_line "SDD_CHANGES=add-login" "$out" "only the branch's change"

    echo "== uncommitted and untracked work"
    new_repo sdd
    echo two > src/app.txt && commit_all code
    make_change wip
    run --base main
    assert_no_key "SDD_CHANGES" "$out" "untracked change folder is ignored (the review never sees it)"
    assert_line "SDD_MODE=general" "$out" "so the mode is general"
    must git add openspec/changes/wip
    run --base main
    assert_line "SDD_CHANGES=wip" "$out" "staged change folder counts"
    assert_line "SDD_MODE=sdd" "$out" "sdd mode"

    echo "== non-ASCII change name"
    new_repo sdd
    make_change "café" && commit_all unicode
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

    echo "== empty diff"
    new_repo sdd
    run --base main
    assert_line "SDD_MODE=general" "$out" "nothing changed -> general"

    echo "== hand-edited main spec"
    new_repo sdd
    echo "### Requirement: logout" >> openspec/specs/auth/spec.md
    commit_all handedit
    run --base main
    assert_line "SDD_SPECS_EDITED=true" "$out" "hand edit flagged"
    assert_line "SDD_MODE=sdd" "$out" "spec-only diff -> sdd"
    assert_no_key "SDD_CHANGES" "$out" "with no change"

    echo "== openspec/ file outside specs/ and changes/"
    new_repo sdd
    echo x > openspec/project.md && commit_all project
    run --base main
    assert_line "SDD_MODE=general" "$out" "not an all-openspec diff"

    echo "== a code file renamed into openspec/specs/"
    new_repo sdd
    must git mv src/app.txt openspec/specs/auth/app.md && commit_all rename
    run --base main
    assert_line "SDD_SPECS_EDITED=true" "$out" "rename seen as an add under specs/"
    assert_line "SDD_MODE=general" "$out" "and a delete outside openspec/"

    echo "== path with a quote and a backslash"
    new_repo sdd
    if echo x > 'openspec/specs/auth/a"b\c.md' 2>/dev/null; then
        commit_all odd
        run --base main
        assert_line "SDD_SPECS_EDITED=true" "$out" "unquoted with -z"
    else
        echo "  SKIP file system refuses the name"
    fi
}

# archive_setup [<change-name>]: main holds an active change; feature archives it
# with a dated folder (or the whole name, when it already starts with a date) and
# merges a requirement into the main spec.
archive_setup() {
    local c="${1:-add-login}"
    new_repo sdd
    must git checkout -q main
    make_change "$c"
    commit_all "change merged"
    must git checkout -q feature
    must git merge -q --ff-only main
    archive_move "$c"
    echo "### Requirement: logout" >> openspec/specs/auth/spec.md
}
# archive_move <change>: move a change into a dated archive folder; sets ARCH
archive_move() {
    ARCH="2026-12-01-$1"
    case "$1" in 20[0-9][0-9]-*) ARCH="$1" ;; esac
    mkdir -p openspec/changes/archive
    must git mv "openspec/changes/$1" "openspec/changes/archive/$ARCH"
}

# The archive checks and the ways around them.
area_archive() {
    echo "== clean archive-only PR"
    archive_setup
    commit_all archive
    run --base main
    assert_line "SDD_MODE=archive" "$out" "archive mode"
    assert_line "SDD_ARCHIVE_ONLY=true" "$out" "archive only"
    assert_line "SDD_ARCHIVED=2026-12-01-add-login" "$out" "names the archive folder"
    assert_line "SDD_SPECS_EDITED=false" "$out" "spec edits by a passing archive are not hand edits"
    assert_no_key "SDD_CHANGES" "$out" "archived change is not active"
    assert_no_key "SDD_ARCHIVE_NOTE" "$out" "no note"
    assert_no_key "SDD_CHANGES_DELETED" "$out" "nothing deleted"
    run --base main --mode sdd
    assert_line "SDD_MODE=archive" "$out" "forced sdd still short-circuits an archive"
    run --base main --mode general
    assert_line "SDD_MODE=general" "$out" "mode:general still wins"

    echo "== first archive, with no archive/ folder on the base"
    new_repo sdd
    on_base sh -c 'git rm -q openspec/changes/archive/.gitkeep && mkdir -p openspec/changes/first/specs/auth && echo p > openspec/changes/first/proposal.md && echo d > openspec/changes/first/specs/auth/spec.md && git add -A && git commit -qm first'
    archive_move first && commit_all archive
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=true" "$out" "archive/ created by the PR"

    echo "== two changes archived in one PR"
    new_repo sdd
    must git checkout -q main
    make_change a && make_change b && commit_all two
    must git checkout -q feature && must git merge -q --ff-only main
    archive_move a && archive_move b && commit_all archive
    run --base main
    assert_line "SDD_ARCHIVED=2026-12-01-a,2026-12-01-b" "$out" "both folders"
    assert_line "SDD_ARCHIVE_ONLY=true" "$out" "archive only"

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
    assert_line "SDD_SPECS_EDITED=true" "$out" "a failed archive's spec edits count as hand edits"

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
    assert_line "SDD_ARCHIVED=2026-12-01-add-login" "$out" "the archive is still reported"
    assert_line "SDD_SPECS_EDITED=false" "$out" "a passing archive's spec merge is not a hand edit"
    assert_line "SDD_MODE=general" "$out" "no active change and code -> general"

    echo "== failed archive, spec hand edit and code"
    new_repo sdd
    mkdir -p openspec/changes/archive/2026-12-01-ghost && echo p > openspec/changes/archive/2026-12-01-ghost/proposal.md
    echo "### Requirement: anything" > openspec/specs/auth/spec.md
    echo two > src/app.txt
    commit_all ghost
    run --base main
    assert_line "SDD_SPECS_EDITED=true" "$out" "hand edit still flagged"
    assert_line "SDD_ARCHIVE_NOTE=not-active:2026-12-01-ghost" "$out" "note printed even with code"
    assert_line "SDD_MODE=general" "$out" "general review"

    echo "== archive inside a change PR"
    archive_setup
    make_change next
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

    echo "== bypass: archive folder that archives nothing"
    new_repo sdd
    mkdir -p openspec/changes/archive/2026-12-01-ghost && echo p > openspec/changes/archive/2026-12-01-ghost/proposal.md
    echo "### Requirement: anything" > openspec/specs/auth/spec.md
    commit_all ghost
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=not-active:2026-12-01-ghost" "$out" "names the folder"
    assert_line "SDD_SPECS_EDITED=true" "$out" "the spec edit is a hand edit"
    assert_line "SDD_MODE=sdd" "$out" "sdd review"

    echo "== bypass: clean archive plus an edit to an older archive"
    archive_setup
    commit_all archive
    must git checkout -q main && must git merge -q --ff-only feature
    must git checkout -q -b feature2
    make_change second && commit_all second
    must git checkout -q main && must git merge -q --ff-only feature2
    must git checkout -q -b feature3
    archive_move second
    echo extra >> "openspec/changes/archive/2026-12-01-add-login/proposal.md"
    commit_all sneaky
    run --base main
    assert_line "SDD_ARCHIVE_NOTE=archive-edited:2026-12-01-add-login" "$out" "older archive edit caught"
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"

    echo "== bypass: archive that leaves the change in place"
    archive_setup
    # Put the change back next to its archived copy: a copy, not a move.
    must git checkout -q HEAD -- openspec/changes/add-login
    commit_all "copy not move"
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "a copy is not an archive"
    assert_line "SDD_ARCHIVE_NOTE=not-moved:add-login" "$out" "names the change"

    echo "== bypass: archive that deletes another pending change"
    new_repo sdd
    must git checkout -q main
    make_change keep && make_change drop && commit_all two
    must git checkout -q feature && must git merge -q --ff-only main
    archive_move keep
    must git rm -rq openspec/changes/drop
    commit_all "archive + delete"
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=deleted:drop" "$out" "names the deleted change"
    assert_line "SDD_CHANGES_DELETED=drop" "$out" "and reports it"

    echo "== bypass: the same change archived twice"
    archive_setup
    for f in proposal.md tasks.md specs/auth/spec.md; do
        mkdir -p "openspec/changes/archive/add-login/$(dirname "$f")"
        git show "main:openspec/changes/add-login/$f" > "openspec/changes/archive/add-login/$f"
    done
    commit_all twice
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=archived-twice:add-login" "$out" "named"

    echo "== bypass: clean archive plus a loose file under openspec/changes/"
    archive_setup
    echo x > openspec/changes/notes.md
    commit_all loose
    run --base main
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"
    assert_line "SDD_ARCHIVE_NOTE=loose-file:notes.md" "$out" "named"

    echo "== the change moved on the base after branching"
    archive_setup
    commit_all archive
    must git checkout -q main
    echo edited >> openspec/changes/add-login/proposal.md && commit_all "edited on main"
    must git checkout -q feature
    run --base main
    assert_line "SDD_ARCHIVE_NOTE=changed-on-base:add-login" "$out" "branch is behind the change"
    assert_line "SDD_ARCHIVE_ONLY=false" "$out" "not archive-only"

    echo "== valid archive in an opted-out repo"
    new_repo sdd
    must git checkout -q main
    printf '%s\n' "This repository doesn't use spec-driven development (sdd)." > CLAUDE.md
    make_change add-login && commit_all "optout + change"
    must git checkout -q feature && must git merge -q --ff-only main
    archive_move add-login && commit_all archive
    run --base main
    assert_line "SDD_MODE=general" "$out" "opted out -> general even for an archive"
}

# The base given as a remote-tracking ref, the form deep-review passes. Git Bash
# used to rewrite `refs/remotes/origin/main:<path>` into a Windows path list,
# which this area exists to catch (it runs on the Windows CI runner too).
area_refs() {
    echo "== remote-tracking base ref"
    new_repo sdd
    must git update-ref refs/remotes/origin/main main
    make_change add-login && commit_all change
    run --base refs/remotes/origin/main
    assert_exit 0 "$code" "exit 0"
    assert_line "SDD_REPO=true" "$out" "SDD read through the remote ref"
    assert_line "SDD_MODE=sdd" "$out" "sdd mode"
    assert_line "SDD_CHANGES=add-login" "$out" "names the change"
}

AREAS="usage detection optout changes archive refs"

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
