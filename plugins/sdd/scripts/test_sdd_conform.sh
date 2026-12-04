#!/usr/bin/env bash
# Smoke test for the prototype archive-conformance check (template/scripts/sdd/sdd-conform.mjs).
# It judges results against the real OpenSpec CLI's own archives, so it needs one:
#
#   SDD_TEST_OPENSPEC=<dir whose node_modules holds @fission-ai/openspec> bash plugins/sdd/scripts/test_sdd_conform.sh
#
# Without SDD_TEST_OPENSPEC it says so and exits 0.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
T="$SCRIPT_DIR/../template/scripts/sdd"

if [ -z "${SDD_TEST_OPENSPEC:-}" ]; then
    echo "skipped: set SDD_TEST_OPENSPEC to a directory whose node_modules holds @fission-ai/openspec"
    exit 0
fi
CLI="$SDD_TEST_OPENSPEC/node_modules/@fission-ai/openspec/bin/openspec.js"
[ -f "$CLI" ] || { echo "FAIL: no OpenSpec CLI at $CLI" >&2; exit 1; }

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(mktemp -d)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$TMP_ROOT"' EXIT

openspec() { OPENSPEC_TELEMETRY=0 node "$CLI" "$@" >/dev/null 2>&1; }
conform() { node "$R/scripts/sdd/sdd-conform.mjs" -C "$R" --cli-root "$SDD_TEST_OPENSPEC" "$@"; }

# conform_says <exit> <text> <args...>: exits with <exit>, and the output holds <text>.
conform_says() {
    local want="$1" text="$2" got=0
    shift 2
    conform "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got"; }
    grep -qF -- "$text" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out" >&2; fail "output lacks: $text"; }
}

# A repository with the sdd scripts, one main spec and one change touching it and a new spec.
R="$TMP_ROOT/repo"
git init -q -b main "$R"
git -C "$R" config user.email test@example.com
git -C "$R" config user.name Test
git -C "$R" config core.autocrlf false
mkdir -p "$R/scripts/sdd" "$R/openspec/specs/menu" "$R/openspec/changes/a-menu/specs/menu" "$R/openspec/changes/a-menu/specs/orders"
cp "$T"/*.mjs "$R/scripts/sdd/"
echo '{"name":"x","private":true}' > "$R/package.json"
cat > "$R/openspec/specs/menu/spec.md" <<'EOF'
# menu Specification

## Purpose
The menu shows dishes to customers so they can choose what to order.

## Requirements

### Requirement: Show dishes
The system SHALL list every dish.

#### Scenario: List
- **WHEN** a customer opens the menu
- **THEN** every dish is shown

### Requirement: Prices
The system SHALL show prices.

#### Scenario: Price
- **WHEN** a dish is shown
- **THEN** its price is shown

### Requirement: Old thing
The system SHALL do the old thing.

#### Scenario: Old
- **WHEN** a customer asks for the old thing
- **THEN** it is done
EOF
printf '## Why\nBecause.\n\n## What Changes\n- Allergens, local prices.\n' > "$R/openspec/changes/a-menu/proposal.md"
printf -- '- [x] 1.1 Do it\n' > "$R/openspec/changes/a-menu/tasks.md"
cat > "$R/openspec/changes/a-menu/specs/menu/spec.md" <<'EOF'
## ADDED Requirements

### Requirement: Allergens
The system SHALL show allergens.

#### Scenario: Allergen
- **WHEN** a dish is shown
- **THEN** its allergens are shown

## MODIFIED Requirements

### Requirement: Prices
The system SHALL show prices in the local currency.

#### Scenario: Price
- **WHEN** a dish is shown
- **THEN** its price is shown in the local currency

## REMOVED Requirements

### Requirement: Old thing
**Reason**: Nobody uses it.
**Migration**: None.

## RENAMED Requirements

- FROM: `### Requirement: Show dishes`
- TO: `### Requirement: List dishes`
EOF
cat > "$R/openspec/changes/a-menu/specs/orders/spec.md" <<'EOF'
## Purpose
Orders let customers buy the dishes they picked from the menu.

## ADDED Requirements

### Requirement: Place order
The system SHALL accept orders.

#### Scenario: Order
- **WHEN** a customer submits an order
- **THEN** it is accepted
EOF
node "$R/scripts/sdd/sdd-specs.mjs" pin -C "$R" --cli-root "$SDD_TEST_OPENSPEC" a-menu >/dev/null
git -C "$R" add -A
git -C "$R" commit -q -m base
BASE="$(git -C "$R" rev-parse HEAD)"

# archived [name]: a branch with the real CLI's archive of a-menu committed on it; prints nothing.
archived() {
    git -C "$R" checkout -q -B "$1" "$BASE"
    (cd "$R" && openspec archive a-menu --yes)
    git -C "$R" add -A
    git -C "$R" commit -q -m "archive"
}
# tamper <message>: commits whatever the caller changed on the current branch.
tamper() {
    git -C "$R" add -A
    git -C "$R" commit -q -m "$1"
}
MENU="$R/openspec/specs/menu/spec.md"

# --- the CLI's own archive conforms ---
archived real
conform_says 0 'archive-conformance: success' --base "$BASE" --result real
grep -qF -- '- note: orders: new spec' "$TMP_ROOT/out" || fail "no note for the new spec"
pass "OpenSpec's own archive conforms, with a note for the spec it created"

# --- the same requirements written differently (as an agent might) still conform ---
archived reworded
node -e '
  const fs = require("fs"); const f = process.argv[1]
  const t = fs.readFileSync(f, "utf8")
  const [head, body] = t.split("## Requirements\n")
  const blocks = body.split(/\n(?=### Requirement:)/).map(x => x.trim())
  fs.writeFileSync(f, (head + "## Requirements\n\n\n" + blocks.reverse().join("\n\n\n") + "   \n").replace(/\n/g, "\r\n"))
' "$MENU"
tamper "reorder, CRLF, extra blank lines"
conform_says 0 'archive-conformance: success' --base "$BASE" --result reworded
pass "reordered requirements with other line endings and blank lines conform"

# --- not an archive ---
conform_says 0 'archive-conformance: not-an-archive-pr' --base "$BASE" --result "$BASE"
pass "a result with no archive folder is not an archive PR"

# --- a requirement no delta changes, edited ---
archived edited
sed -i 's/The system SHALL list every dish\./The system SHALL list some dishes./' "$MENU"
tamper "edit"
conform_says 1 'menu / List dishes: differs from what the deltas give' --base "$BASE" --result edited
pass "an edit no delta makes fails"

# --- an ADDED requirement left out ---
archived dropped
node -e '
  const fs = require("fs"); const f = process.argv[1]
  fs.writeFileSync(f, fs.readFileSync(f, "utf8").replace(/### Requirement: Allergens[\s\S]*$/, ""))
' "$MENU"
tamper "drop"
conform_says 1 'menu / Allergens: missing from the result' --base "$BASE" --result dropped
pass "a dropped ADDED requirement fails"

# --- a requirement no delta adds ---
archived extra
printf '\n### Requirement: Discounts\nThe system SHALL apply discounts.\n' >> "$MENU"
tamper "extra"
conform_says 1 'menu / Discounts: in the result, but no delta adds it' --base "$BASE" --result extra
pass "a requirement no delta adds fails"

# --- the Purpose rewritten ---
archived purpose
sed -i 's/so they can choose what to order/so they can browse/' "$MENU"
tamper "purpose"
conform_says 1 'menu: text outside the requirements changed' --base "$BASE" --result purpose
pass "a rewritten Purpose fails"

# --- the archived change itself edited ---
archived history
f="$(ls -d "$R"/openspec/changes/archive/*-a-menu)/proposal.md"
echo "Edited." >> "$f"
tamper "history"
conform_says 1 'is not openspec/changes/a-menu moved unchanged' --base "$BASE" --result history
pass "an archived change that isn't moved unchanged fails"

# --- a file outside openspec/ ---
archived outside
echo "x" > "$R/other.txt"
tamper "outside"
conform_says 1 'changed outside openspec/: other.txt' --base "$BASE" --result outside
pass "a change outside openspec/ fails"

# --- a main spec that moved after the pins were taken ---
git -C "$R" checkout -q -B moved "$BASE"
sed -i 's/The system SHALL show prices\./The system SHALL show prices with tax./' "$MENU"
tamper "main spec moved"
MOVED="$(git -C "$R" rev-parse HEAD)"
(cd "$R" && openspec archive a-menu --yes) || true
tamper "archive over a moved spec"
conform_says 1 'a-menu: menu / Prices changed since the delta was written' --base "$MOVED" --result moved
pass "a stale pin fails"

# --- usage ---
got=0
node "$R/scripts/sdd/sdd-conform.mjs" --base "$BASE" >/dev/null 2>&1 || got=$?
[ "$got" = 2 ] || fail "expected a usage error, got $got"
pass "a missing --result is a usage error"

echo "all sdd-conform tests passed"
