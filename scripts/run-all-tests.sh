#!/usr/bin/env bash
# Runs every test in this repository: the ones CI runs and the ones it doesn't, as listed in
# scripts/all-tests.txt. Each test runs from the repository root in its own bash, with its output
# in a log file; a failing test's last lines are printed. Every test runs even when one fails.
#
#   bash scripts/run-all-tests.sh                  # every test
#   bash scripts/run-all-tests.sh sdd-smoke ci-smoke   # only these
#   bash scripts/run-all-tests.sh --list           # the names, one per line
#
# Git runs with a global config of its own (a CI identity, nothing else) in place of yours, so
# your user.email, aliases, core.hooksPath and global ignore and attributes files never reach a
# test; inherited GIT_DIR-style variables are cleared. That needs git 2.32 or later, which is
# checked. Git's system config is left as it is, as on a CI runner.
# A test whose requirement (all-tests.txt explains them) is missing is skipped and named.
# Exit: 0 when nothing failed; 1 when a test failed, when a test named on the command line was
# skipped, or when nothing passed because everything was skipped; 2 for bad usage or old git.
# RUN_ALL_TESTS_MANIFEST replaces all-tests.txt (scripts/test_run-all-tests.sh uses it).
# On Windows, run scripts/Invoke-TestsInWsl.ps1 instead: it runs this inside WSL.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MANIFEST="${RUN_ALL_TESTS_MANIFEST:-$SCRIPT_DIR/all-tests.txt}"

usage() {
    echo "usage: bash scripts/run-all-tests.sh [--list | <name>...]" >&2
    exit 2
}

[ -f "$MANIFEST" ] || { echo "run-all-tests.sh: no test list at $MANIFEST" >&2; exit 2; }

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# The list, parsed once: NAMES, REQS and CMDS hold one entry per test, in file order.
# Only the first two `|` separate fields, so a command may contain `|` and `||`.
NAMES=(); REQS=(); CMDS=()
lineno=0
while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    case "$(trim "$line")" in ''|'#'*) continue ;; esac
    case "$line" in
        *'|'*'|'*) ;;
        *) echo "run-all-tests.sh: $MANIFEST line $lineno: expected 'name | requires | command'" >&2; exit 2 ;;
    esac
    name="$(trim "${line%%|*}")"; rest="${line#*|}"
    req="$(trim "${rest%%|*}")"; cmd="$(trim "${rest#*|}")"
    if [ -z "$name" ] || [ -z "$cmd" ]; then
        echo "run-all-tests.sh: $MANIFEST line $lineno: a test needs a name and a command" >&2; exit 2
    fi
    # The name becomes a log file name.
    case "$name" in
        *[!A-Za-z0-9._-]*|.*) echo "run-all-tests.sh: $MANIFEST line $lineno: '$name' is not a plain name (letters, digits, . _ -)" >&2; exit 2 ;;
    esac
    for n in ${NAMES[@]+"${NAMES[@]}"}; do
        [ "$n" != "$name" ] || { echo "run-all-tests.sh: $MANIFEST line $lineno: '$name' is listed twice" >&2; exit 2; }
    done
    old_ifs="$IFS"; IFS=','; set -f
    for r in $req; do
        case "$(trim "$r")" in
            -|python3|pwsh|node|node22|pil|venv) ;;
            *) echo "run-all-tests.sh: $MANIFEST line $lineno: unknown requirement '$(trim "$r")'" >&2; exit 2 ;;
        esac
    done
    IFS="$old_ifs"; set +f
    NAMES+=("$name"); REQS+=("$req"); CMDS+=("$cmd")
done < "$MANIFEST"

if [ "${1:-}" = --list ]; then
    [ $# -eq 1 ] || usage
    printf '%s\n' ${NAMES[@]+"${NAMES[@]}"}
    exit 0
fi
case "${1:-}" in -*) usage ;; esac

# Which tests to run, as indexes into the arrays above.
SELECTED=()
if [ $# -eq 0 ]; then
    i=0; while [ $i -lt ${#NAMES[@]} ]; do SELECTED+=("$i"); i=$((i + 1)); done
else
    for want in "$@"; do
        found=""
        i=0; while [ $i -lt ${#NAMES[@]} ]; do
            [ "${NAMES[$i]}" = "$want" ] && found=$i
            i=$((i + 1))
        done
        [ -n "$found" ] || { echo "run-all-tests.sh: no test named '$want'; --list prints them" >&2; exit 2; }
        SELECTED+=("$found")
    done
fi

# Prints why requirement $1 is missing, or nothing when it is met.
missing() {
    case "$1" in
        -|'') ;;
        python3) command -v python3 >/dev/null 2>&1 || echo "python3 not found" ;;
        pwsh) command -v pwsh >/dev/null 2>&1 || echo "pwsh not found" ;;
        node) command -v node >/dev/null 2>&1 || echo "node not found" ;;
        node22)
            if ! command -v node >/dev/null 2>&1; then echo "node 22 or later not found"
            else
                local v; v="$(node --version 2>/dev/null)"; v="${v#v}"
                [ "${v%%.*}" -ge 22 ] 2>/dev/null || echo "needs node 22 or later, found node $v"
            fi ;;
        pil)
            if ! command -v python3 >/dev/null 2>&1; then echo "python3 not found"
            else python3 -c 'import PIL' >/dev/null 2>&1 || echo "needs Python's Pillow (pip install pillow)"
            fi ;;
        venv)
            if ! command -v python3 >/dev/null 2>&1; then echo "python3 not found"
            else python3 -c 'import ensurepip, venv' >/dev/null 2>&1 \
                     || echo "needs python3 -m venv to work (on Debian/Ubuntu: apt install python3-venv)"
            fi ;;
    esac
}

LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/run-all-tests.XXXXXX")" && [ -d "$LOG_DIR" ] \
    || { echo "run-all-tests.sh: could not make a temporary directory in ${TMPDIR:-/tmp}" >&2; exit 2; }
trap 'echo "run-all-tests.sh: interrupted; logs in $LOG_DIR" >&2; exit 130' INT TERM

# Nothing the caller's git environment points at reaches a test.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CEILING_DIRECTORIES \
    GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT \
    GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
: > "$LOG_DIR/empty"
GIT_CONFIG_GLOBAL="$LOG_DIR/gitconfig"
printf '[user]\n\tname = CI\n\temail = ci@example.com\n[core]\n\texcludesFile = %s\n\tattributesFile = %s\n' \
    "$LOG_DIR/empty" "$LOG_DIR/empty" > "$GIT_CONFIG_GLOBAL"
export GIT_CONFIG_GLOBAL
# Git before 2.32 ignores GIT_CONFIG_GLOBAL and would hand your own config to every test.
if [ "$(git config --global --get user.email 2>/dev/null)" != ci@example.com ]; then
    echo "run-all-tests.sh: this git ($(git --version 2>/dev/null)) ignores GIT_CONFIG_GLOBAL, so tests would see your own git config; git 2.32 or later is needed" >&2
    rm -rf "$LOG_DIR"
    exit 2
fi

passed=(); failed=(); skipped=()
named_skipped=""
start=$SECONDS
for i in ${SELECTED[@]+"${SELECTED[@]}"}; do
    name="${NAMES[$i]}"
    why=""
    old_ifs="$IFS"; IFS=','; set -f
    for r in ${REQS[$i]}; do
        IFS="$old_ifs"
        m="$(missing "$(trim "$r")")"
        [ -z "$m" ] || { why="$m"; break; }
    done
    IFS="$old_ifs"; set +f
    if [ -n "$why" ]; then
        echo "SKIP  $name: $why"
        skipped+=("$name ($why)")
        [ $# -eq 0 ] || named_skipped=yes
        continue
    fi
    t=$SECONDS
    log="$LOG_DIR/$name.log"
    if (cd "$ROOT" && bash -c "${CMDS[$i]}") </dev/null >"$log" 2>&1; then
        echo "PASS  $name ($((SECONDS - t))s)"
        passed+=("$name")
    else
        echo "FAIL  $name ($((SECONDS - t))s), last lines of $log:"
        tail -n 25 "$log" | sed 's/^/      /'
        failed+=("$name")
    fi
done

echo
echo "run-all-tests.sh: ${#passed[@]} passed, ${#failed[@]} failed, ${#skipped[@]} skipped in $((SECONDS - start))s"
[ ${#skipped[@]} -eq 0 ] || printf '  skipped: %s\n' "${skipped[@]}"
if [ ${#failed[@]} -gt 0 ]; then
    printf '  failed:  %s\n' "${failed[@]}"
    echo "  logs:    $LOG_DIR"
    exit 1
fi
rm -rf "$LOG_DIR"
if [ -n "$named_skipped" ]; then
    echo "run-all-tests.sh: a test named on the command line was skipped; install what it needs" >&2
    exit 1
fi
if [ ${#passed[@]} -eq 0 ] && [ ${#skipped[@]} -gt 0 ]; then
    echo "run-all-tests.sh: nothing passed: every test was skipped" >&2
    exit 1
fi
exit 0
