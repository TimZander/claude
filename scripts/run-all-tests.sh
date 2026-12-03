#!/usr/bin/env bash
# Runs every test in this repository: the ones CI runs and the ones it doesn't, as listed in
# scripts/all-tests.txt. Each test runs from the repository root in its own bash, with its output
# in a log file; a failing test's last lines are printed. Every test runs even when one fails.
#
#   bash scripts/run-all-tests.sh                  # every test
#   bash scripts/run-all-tests.sh sdd-smoke ci-smoke   # only these
#   bash scripts/run-all-tests.sh --list           # the names, one per line
#
# Git runs with a global config of its own (a CI identity, nothing else), the way a fresh CI
# runner sees it: your user.email, aliases and core.hooksPath never reach a test.
# A test whose requirement (all-tests.txt explains them) is missing is skipped and named.
# Exit: 0 when nothing failed, 1 when a test failed, 2 for bad usage.
# RUN_ALL_TESTS_MANIFEST replaces all-tests.txt (scripts/test_run-all-tests.sh uses it).
# On Windows, run scripts/Test-InWsl.ps1 instead: it runs this inside WSL.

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
    for n in ${NAMES[@]+"${NAMES[@]}"}; do
        [ "$n" != "$name" ] || { echo "run-all-tests.sh: $MANIFEST line $lineno: '$name' is listed twice" >&2; exit 2; }
    done
    old_ifs="$IFS"; IFS=','
    for r in $req; do
        case "$(trim "$r")" in
            -|python3|pwsh|node|node22|pil|venv) ;;
            *) echo "run-all-tests.sh: $MANIFEST line $lineno: unknown requirement '$(trim "$r")'" >&2; exit 2 ;;
        esac
    done
    IFS="$old_ifs"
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
        pil) python3 -c 'import PIL' >/dev/null 2>&1 || echo "needs Python's Pillow (pip install pillow)" ;;
        venv) python3 -c 'import ensurepip, venv' >/dev/null 2>&1 \
                  || echo "needs python3 -m venv to work (on Debian/Ubuntu: apt install python3-venv)" ;;
    esac
}

LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/run-all-tests.XXXXXX")"
GIT_CONFIG_GLOBAL="$LOG_DIR/gitconfig"
printf '[user]\n\tname = CI\n\temail = ci@example.com\n' > "$GIT_CONFIG_GLOBAL"
export GIT_CONFIG_GLOBAL

passed=(); failed=(); skipped=()
start=$SECONDS
for i in ${SELECTED[@]+"${SELECTED[@]}"}; do
    name="${NAMES[$i]}"
    why=""
    old_ifs="$IFS"; IFS=','
    for r in ${REQS[$i]}; do
        IFS="$old_ifs"
        m="$(missing "$(trim "$r")")"
        [ -z "$m" ] || { why="$m"; break; }
    done
    IFS="$old_ifs"
    if [ -n "$why" ]; then
        echo "SKIP  $name: $why"
        skipped+=("$name ($why)")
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
exit 0
