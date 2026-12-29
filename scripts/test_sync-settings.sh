#!/usr/bin/env bash
# Tests for scripts/sync-settings.sh, the settings step setup-env.sh runs.
# Uses the real standards/settings.json and standards/withdrawn-allow.json
# against temp targets. Needs python3 or python on PATH.
#
# Invoke: bash scripts/test_sync-settings.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SYNC="$SCRIPT_DIR/sync-settings.sh"
TEAM="$REPO_ROOT/standards/settings.json"
LIST="$REPO_ROOT/standards/withdrawn-allow.json"

PY=""
for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then PY="$candidate"; break; fi
done
if [ -z "$PY" ]; then
    echo "FAIL: python3 or python is required"
    exit 1
fi

fail=0
pass=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

check() {
    local label="$1"; shift
    if "$@"; then
        pass=$((pass + 1)); echo "  PASS $label"
    else
        fail=$((fail + 1)); echo "  FAIL $label"
    fi
}

# Prints a value from a settings file: allow, ask-count or valid.
json_query() {
    "$PY" - "$1" "$2" <<'ENDOFPY'
import json, sys
path, what = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(path, encoding="utf-8"))
except ValueError:
    print("invalid")
    raise SystemExit
if what == "allow":
    print("|".join(data["permissions"]["allow"]))
elif what == "ask-count":
    print(len(data["permissions"]["ask"]))
else:
    print("valid")
ENDOFPY
}

TEAM_ASK_COUNT="$(json_query "$TEAM" ask-count)"
OLD='{"permissions": {"allow": ["Bash(git log:*)", "Bash(dotnet test *)", "Bash(gh pr view:*)"]}}'

echo "1) usage error"
bash "$SYNC" a b >/dev/null 2>&1; code=$?
check "two arguments exit 2" [ "$code" -eq 2 ]

echo "2) no settings file yet: the team file is copied in"
target="$TMP/new/settings.json"; mkdir -p "$TMP/new"
out="$(bash "$SYNC" "$TEAM" "$LIST" "$target" 2>&1)"; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "target equals the team file" cmp -s "$TEAM" "$target"
check "reports the copy" grep -q "Created $target" <<<"$out"

echo "3) old grants are removed, the personal entry kept, a backup written"
mkdir -p "$TMP/old"; target="$TMP/old/settings.json"
printf '%s\n' "$OLD" > "$target"
bash "$SYNC" "$TEAM" "$LIST" "$target" >"$TMP/old/out" 2>"$TMP/old/err"; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "allow keeps only the personal entry" [ "$(json_query "$target" allow)" = "Bash(dotnet test *)" ]
check "every team ask rule arrives" [ "$(json_query "$target" ask-count)" = "$TEAM_ASK_COUNT" ]
check "the previous file is kept as .team-sync.bak" [ "$(cat "$target.team-sync.bak")" = "$OLD" ]
check "removals are reported in file order" diff -q \
    <(grep '^removed withdrawn team grant:' "$TMP/old/err") \
    <(printf 'removed withdrawn team grant: %s\n' 'Bash(git log:*)' 'Bash(gh pr view:*)')
check "the keep-it hint is printed" grep -q 'Bash(git log \*)' "$TMP/old/err"
check "the merge is reported on stdout" grep -q "Merged team settings into $target" "$TMP/old/out"
check "no message leaks into the written file" bash -c '! grep -q "removed withdrawn" "$1"' _ "$target"

echo "4) a second run changes nothing"
cp "$target" "$TMP/old/first"
rm "$target.team-sync.bak"
out="$(bash "$SYNC" "$TEAM" "$LIST" "$target" 2>&1)"; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "file unchanged" cmp -s "$TMP/old/first" "$target"
check "reports up to date" grep -q 'already up to date' <<<"$out"
check "removes nothing" bash -c '! grep -q "removed withdrawn" <<<"$1"' _ "$out"
check "writes no backup" [ ! -e "$target.team-sync.bak" ]

echo "4b) a file synced before the ask rules were withdrawn loses exactly those"
mkdir -p "$TMP/ask"; target="$TMP/ask/settings.json"
printf '%s\n' '{"permissions": {"allow": ["Bash(git log:*)"], "ask": ["Bash(git *--no-index*)", "Bash(git *push *--force*)", "Bash(mine *)"]}}' > "$target"
bash "$SYNC" "$TEAM" "$LIST" "$target" >/dev/null 2>"$TMP/ask/err"; code=$?
check "exit 0" [ "$code" -eq 0 ]
check "the withdrawn ask rule is gone" bash -c '! grep -qF -e "--no-index" "$1"' _ "$target"
check "the force-push rule stays" grep -qF 'Bash(git *push *--force*)' "$target"
check "the personal ask rule stays" [ "$(json_query "$target" ask-count)" -eq "$((TEAM_ASK_COUNT + 1))" ]
check "the old allow entry goes in the same run" [ -z "$(json_query "$target" allow)" ]
check "the ask removal is reported" grep -qxF 'removed withdrawn team ask rule: Bash(git *--no-index*)' "$TMP/ask/err"

echo "5) a missing or malformed withdrawn list never blocks the merge"
printf '{"allow": "Bash(git log:*)"}' > "$TMP/bad-list.json"
for list in "$TMP/missing-list.json" "$TMP/bad-list.json"; do
    name="$(basename "$list" .json)"
    mkdir -p "$TMP/case-$name"; target="$TMP/case-$name/settings.json"
    printf '%s\n' "$OLD" > "$target"
    bash "$SYNC" "$TEAM" "$list" "$target" >/dev/null 2>"$TMP/case-$name/err"; code=$?
    check "$name: exit 1" [ "$code" -eq 1 ]
    check "$name: every team ask rule still arrives" [ "$(json_query "$target" ask-count)" = "$TEAM_ASK_COUNT" ]
    check "$name: nothing is removed" [ "$(json_query "$target" allow)" = "Bash(git log:*)|Bash(dotnet test *)|Bash(gh pr view:*)" ]
    check "$name: the warning names the list" grep -q 'could not read the withdrawn-grants list' "$TMP/case-$name/err"
done

echo "6) an unreadable settings file is left alone"
mkdir -p "$TMP/broken"; target="$TMP/broken/settings.json"
printf '{not json' > "$target"
bash "$SYNC" "$TEAM" "$LIST" "$target" >/dev/null 2>"$TMP/broken/err"; code=$?
check "exit 1" [ "$code" -eq 1 ]
check "file unchanged" [ "$(cat "$target")" = '{not json' ]
check "says the merge failed" grep -q 'settings merge failed' "$TMP/broken/err"

echo "---"
echo "Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
