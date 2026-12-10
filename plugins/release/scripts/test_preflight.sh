#!/usr/bin/env bash
# Smoke test for preflight.sh: usage and missing-ref errors, then one release range in a throwaway
# repo that adds, removes, changes and blanks prod settings, adds a config key and a configuration
# read, adds a health check, and touches a test project (which must be ignored). Offline.
#
#   bash plugins/release/scripts/test_preflight.sh

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
P="$SCRIPT_DIR/preflight.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

TMP_ROOT="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP_ROOT"' EXIT

expect_exit() {
    local want="$1"; shift
    local got=0
    "$@" >"$TMP_ROOT/out" 2>&1 || got=$?
    [ "$got" = "$want" ] || { cat "$TMP_ROOT/out" >&2; fail "expected exit $want, got $got: $*"; }
}
has() { grep -qF -- "$1" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out" >&2; fail "missing: $1"; }; }
lacks() { if grep -qF -- "$1" "$TMP_ROOT/out"; then cat "$TMP_ROOT/out" >&2; fail "unexpected: $1"; fi; }

# --- usage ---
expect_exit 2 bash "$P"
expect_exit 2 bash "$P" only-one-arg
expect_exit 2 bash "$P" a b c d
expect_exit 2 bash "$P" a b --bogus
pass "usage errors exit 2"

expect_exit 3 bash "$P" "$TMP_ROOT" x y
pass "a directory that is not a repository exits 3"

# --- a release range ---
R="$TMP_ROOT/app"
git init -q -b main "$R"
git -C "$R" config user.email test@example.com
git -C "$R" config user.name Test
mkdir -p "$R/App/HealthChecks" "$R/App.Tests"

cat > "$R/azure-pipelines.yml" <<'YAML'
extends:
  parameters:
    test:
      settings:
      - name: OnlyInTest
        value: t
    prod:
      keyVaultUri: https://kv-app-p-26.vault.azure.net/
      settings:
      - name: HealthCheck__Key
        value: $(HealthCheckKeyProd)
      - name: Keep
        value: same
      - name: Change
        value: old
      - name: Drop
        value: gone
YAML
echo '{ "Existing": "x" }' > "$R/App/appsettings.json"
echo 'class Readiness { void Add() { b.AddCheck<CosmosCheck>("cosmos"); } }' > "$R/App/HealthChecks/Readiness.cs"
git -C "$R" add -A && git -C "$R" commit -q -m one
git -C "$R" tag app-release-2026.01.01

cat > "$R/azure-pipelines.yml" <<'YAML'
extends:
  parameters:
    test:
      settings:
      - name: NewOnlyInTest
        value: t
    prod:
      keyVaultUri: https://kv-app-p-26.vault.azure.net/
      settings:
      - name: HealthCheck__Key
        value: $(HealthCheckKeyProd)
      - name: Keep
        value: same
      - name: Change
        value: new  # a comment
      - name: Added
        value: '<TODO>'
      - name: Blank
        value: ''
      - name: Secretish
        value: $(NewProdVariable)
    staging:
      settings:
      - name: NotProd
        value: s
YAML
printf '{ "Existing": "x",\n  "NewKey": "y" }\n' > "$R/App/appsettings.json"
printf 'class Readiness { void Add() {\n  b.AddCheck<CosmosCheck>("cosmos");\n  b.AddCheck<SurveyHubCheck>("survey-hub"); } }\n' > "$R/App/HealthChecks/Readiness.cs"
echo 'class Reader { string X() => _configuration.GetSection("Feature").Value; }' > "$R/App/Reader.cs"
echo 'class T { string X() => _configuration.GetSection("OnlyTests").Value; void H() { b.AddCheck<TestOnly>("t"); } }' > "$R/App.Tests/T.cs"
git -C "$R" add -A && git -C "$R" commit -q -m two

expect_exit 3 bash "$P" "$R" app-release-1999.01.01 main
pass "a missing from-ref exits 3"

expect_exit 0 bash "$P" "$R" app-release-2026.01.01 main
has "added:   Added = <TODO>"
has "added:   Blank = "
has "removed: Drop"
has "changed: Change: old -> new"
has "BAD:     Added"
has "BAD:     Blank"
has "variable: Secretish = \$(NewProdVariable) is new"
lacks "HealthCheck__Key"
lacks "Keep"
lacks "NotProd"
lacks "OnlyInTest"
pass "prod settings: added, removed, changed, unusable and new variables; test and staging ignored"

has 'App/appsettings.json: "NewKey": "y"'
has 'App/Reader.cs: class Reader'
lacks "OnlyTests"
pass "config keys: new appsettings key and configuration read; test project ignored"

has 'added:   App/HealthChecks/Readiness.cs: b.AddCheck<SurveyHubCheck>("survey-hub"); } }'
lacks "TestOnly"
pass "health checks: added registration found; test project ignored"

expect_exit 0 bash "$P" "$R" app-release-2026.01.01 app-release-2026.01.01
[ "$(grep -c '^  none$' "$TMP_ROOT/out")" = 3 ] || { cat "$TMP_ROOT/out" >&2; fail "an empty range should print none three times"; }
pass "an empty range with clean prod values reports none in every section"

expect_exit 0 bash "$P" "$R" main main
has "BAD:     Added"
pass "an unusable prod value is reported even when the range is empty"

expect_exit 0 bash "$P" "$R" app-release-2026.01.01 main --pipeline-file missing.yml
has "missing.yml not found at main"
pass "--pipeline-file names a file that is not there"

echo "all preflight tests passed"
