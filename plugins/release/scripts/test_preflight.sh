#!/usr/bin/env bash
# Smoke test for preflight.sh. Offline, with throwaway repos:
#   - usage and missing-ref errors
#   - a release range of several merges (prod setting, config read, health check, unrelated tip),
#     each of which must show up, and a setting added then removed inside the range, which must not
#   - prod settings added, removed, changed, blank, <TODO>, new $(variable), quoted values with
#     " #", comments, CRLF line endings, and entries the parser cannot read (flow, block scalar)
#   - other prod parameters, test and staging blocks ignored
#   - config keys (key only, never the value), lowercase _configuration[...], test projects
#     skipped but a production SpeedTest.cs kept
#   - health checks added, removed, moved (not reported), and removed with a deleted file
#   - no prod block, a missing pipeline file, a from-ref that is not an ancestor, and a hostile
#     git config (diff.noprefix, color)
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
# Exact line match, so a stray suffix (an unstripped comment) fails.
has() { grep -qxF -- "$1" "$TMP_ROOT/out" || { cat "$TMP_ROOT/out" >&2; fail "missing line: $1"; }; }
lacks() { if grep -qF -- "$1" "$TMP_ROOT/out"; then cat "$TMP_ROOT/out" >&2; fail "unexpected: $1"; fi; }
# The lines of one section (between its "== <title>" header and the next blank line).
section() { awk -v t="== $1" 'index($0, t) == 1 { on = 1; next } on && /^$/ { exit } on' "$TMP_ROOT/out"; }
section_is() {
    local got; got="$(section "$1")"
    [ "$got" = "$2" ] || { cat "$TMP_ROOT/out" >&2; fail "section '$1' was '$got', expected '$2'"; }
}

section_sorted_is() {
    local got; got="$(section "$1" | sort)"
    [ "$got" = "$2" ] || { cat "$TMP_ROOT/out" >&2; fail "section '$1' was '$got', expected '$2'"; }
}

new_repo() {
    git init -q -b main "$1"
    git -C "$1" config user.email test@example.com
    git -C "$1" config user.name Test
}
commit_all() { git -C "$R" add -A && git -C "$R" commit -q -m "$1"; }
# A --no-ff merge of a topic branch whose one commit runs "$2" (a shell snippet) in the repo.
merge() {
    git -C "$R" checkout -q -b topic
    (cd "$R" && eval "$2")
    commit_all "topic: $1"
    git -C "$R" checkout -q main
    git -C "$R" merge -q --no-ff -m "$1" topic
    git -C "$R" branch -q -D topic
}

# --- usage ---
expect_exit 2 bash "$P"
grep -q '^usage:' "$TMP_ROOT/out" || fail "usage message missing"
expect_exit 2 bash "$P" only-one-arg
expect_exit 2 bash "$P" a b c d
expect_exit 2 bash "$P" a b --bogus
grep -q 'unknown option: --bogus' "$TMP_ROOT/out" || fail "unknown option message missing"
expect_exit 2 bash "$P" a b --pipeline-file
expect_exit 2 bash "$P" --help
expect_exit 3 bash "$P" "$TMP_ROOT" x y
grep -q 'not a git repository' "$TMP_ROOT/out" || fail "not-a-repo message missing"
pass "usage errors exit 2 with a message; a directory that is not a repository exits 3"

# --- the release range ---
R="$TMP_ROOT/app"
new_repo "$R"
mkdir -p "$R/App/HealthChecks" "$R/App.Tests" "$R/App"

# CRLF on purpose: a Windows checkout may commit the pipeline file that way.
printf '%s\r\n' \
    'extends:' \
    '  parameters:' \
    '    test:' \
    '      settings:' \
    '      - name: OnlyInTest' \
    '        value: t' \
    '    prod:' \
    '      keyVaultUri: https://kv-app-p-26.vault.azure.net/' \
    '      securePay:' \
    "        merchantNumber: '111'" \
    '      settings:' \
    '      - name: HealthCheck__Key' \
    '        value: $(HealthCheckKeyProd)' \
    '      - name: Keep' \
    '        value: same' \
    '      - name: Change' \
    '        value: old' \
    '      - name: Drop' \
    '        value: gone' \
    '      - name: AlsoInTest' \
    '        value: p' \
    > "$R/azure-pipelines.yml"
echo '{ "Existing": "x" }' > "$R/App/appsettings.json"
printf 'class Readiness {\n  void Add() {\n    b.AddCheck<CosmosCheck>("cosmos");\n    b.AddCheck<OldCheck>("old");\n  }\n}\n' > "$R/App/HealthChecks/Readiness.cs"
echo 'public sealed class GoneCheck : IHealthCheck { }' > "$R/App/HealthChecks/GoneCheck.cs"
echo 'class T { }' > "$R/App.Tests/T.cs"
commit_all one
git -C "$R" tag app-release-2026.01.01

# PR 1: prod settings.
merge "Merged PR 1: prod settings" '
printf "%s\r\n" \
    "extends:" \
    "  parameters:" \
    "    test:" \
    "      settings:" \
    "      - name: NewOnlyInTest" \
    "        value: t" \
    "      - name: AlsoInTest" \
    "        value: t" \
    "    prod:" \
    "      keyVaultUri: https://kv-app-p-26.vault.azure.net/" \
    "      securePay:" \
    "        merchantNumber: '\''222'\''" \
    "      settings:" \
    "      - name: HealthCheck__Key" \
    "        value: \$(HealthCheckKeyProd)" \
    "      - name: Keep" \
    "        value: same" \
    "      - name: Change" \
    "        value: new  # a comment" \
    "      - name: Quoted" \
    "        value: '\''a # b'\''" \
    "      - name: Added" \
    "        value: \"<TODO>\"" \
    "      - name: Blank" \
    "        value: '\'''\''" \
    "      - name: Secretish" \
    "        value: \$(NewProdVariable)" \
    "      - { name: Flow, value: x }" \
    "      - name: Folded" \
    "        value: >-" \
    "          long text" \
    "      - name: AfterFolded" \
    "        value: z" \
    "    staging:" \
    "      settings:" \
    "      - name: NotProd" \
    "        value: s" \
    > azure-pipelines.yml'
# PR 2: config keys and reads, including a production file named like a test and a test project.
merge "Merged PR 2: config" '
printf "{ \"Existing\": \"x\",\n  \"NewKey\": \"secret-value-do-not-print\" }\n" > App/appsettings.json
echo "class Reader { string X() => _configuration[\"Feature:Flag\"]; }" > App/Reader.cs
echo "class SpeedTest { string X() => configuration.GetSection(\"Speed\").Value; }" > App/SpeedTest.cs
echo "class T { string X() => _configuration.GetSection(\"OnlyTests\").Value; void H() { b.AddCheck<TestOnly>(\"t\"); } }" > App.Tests/T.cs'
# PR 3: health checks: one added, one removed, one moved (reordered), one deleted with its file.
merge "Merged PR 3: health" '
printf "class Readiness {\n  void Add() {\n    b.AddCheck<SurveyHubCheck>(\"survey-hub\");\n    b.AddCheck<CosmosCheck>(\"cosmos\");\n  }\n}\n" > App/HealthChecks/Readiness.cs
git rm -q App/HealthChecks/GoneCheck.cs'
# PR 4: a prod setting added and taken out again inside the range.
merge "Merged PR 4: temporary" 'sed -i "s/name: Keep/name: Temporary/" azure-pipelines.yml'
merge "Merged PR 5: undo temporary" 'sed -i "s/name: Temporary/name: Keep/" azure-pipelines.yml'
# PR 6: an unrelated change at the tip.
merge "Merged PR 6: docs" 'echo readme > README.md'

expect_exit 3 bash "$P" "$R" app-release-1999.01.01 main
expect_exit 3 bash "$P" "$R" app-release-2026.01.01 no-such-ref
pass "a missing from-ref or to-ref exits 3"

expect_exit 0 bash "$P" "$R" app-release-2026.01.01 main
lacks "WARNING"
has "  added:    Added = <TODO>"
has "  added:    Blank = "
has "  added:    Quoted = a # b"
has "  added:    Secretish = \$(NewProdVariable)"
has "  removed:  Drop (a deploy never deletes an App Service setting: delete it from the prod app by hand)"
has "  changed:  Change: old -> new"
has "  BAD:      Added has no usable prod value ('<TODO>'): the build fails and the template writes nothing"
has "  BAD:      Blank has no usable prod value (''): the build fails and the template writes nothing"
has "  variable: Secretish = \$(NewProdVariable) is new: check the pipeline defines it"
has "  UNREAD:   - { name: Flow, value: x } (not parsed: check this entry by hand)"
has "  UNREAD:   Folded: value: >- (not parsed: check this entry by hand)"
has "  added:    AfterFolded = z"
lacks "a comment"
lacks "HealthCheck__Key"
lacks "Keep"
lacks "Temporary"
lacks "NotProd"
lacks "OnlyInTest"
has "  removed:  AlsoInTest (a deploy never deletes an App Service setting: delete it from the prod app by hand)"
lacks "long text"
pass "prod settings across several merges (CRLF): added, removed (also when the name is under test:), changed, BAD, new variables, quoted #, unread entries; in-range churn and other blocks ignored"

section_is "other prod parameters" "$(printf '  added:    merchantNumber: '\''222'\''\n  removed:  merchantNumber: '\''111'\''')"
pass "other prod parameters: a changed securePay value"

has '  App/appsettings.json: "NewKey"'
lacks "secret-value-do-not-print"
lacks '"Existing"'
has '  App/Reader.cs: class Reader { string X() => _configuration["Feature:Flag"]; }'
has '  App/SpeedTest.cs: class SpeedTest { string X() => configuration.GetSection("Speed").Value; }'
lacks "OnlyTests"
pass "config keys: key only, lowercase _configuration[...], SpeedTest.cs kept, test project skipped"

section_sorted_is "health checks (a new one has to pass in production, or the deploy fails)" "$(printf '%s\n' \
    '  removed:  App/HealthChecks/Readiness.cs: b.AddCheck<OldCheck>("old");' \
    '  removed:  App/HealthChecks/GoneCheck.cs: public sealed class GoneCheck : IHealthCheck { }' \
    '  added:    App/HealthChecks/Readiness.cs: b.AddCheck<SurveyHubCheck>("survey-hub");' | sort)"
pass "health checks: added, removed, deleted with its file; a moved check and a test project's are not reported"

# A hostile user git config must not change what the diff parsers see.
mkdir -p "$TMP_ROOT/home"
printf '[diff]\n\tnoprefix = true\n\tmnemonicPrefix = true\n[color]\n\tdiff = always\n[core]\n\tquotePath = true\n' > "$TMP_ROOT/home/gitconfig"
cp "$TMP_ROOT/out" "$TMP_ROOT/expected"
expect_exit 0 env GIT_CONFIG_GLOBAL="$TMP_ROOT/home/gitconfig" bash "$P" "$R" app-release-2026.01.01 main
diff -u "$TMP_ROOT/expected" "$TMP_ROOT/out" >&2 || fail "output changed under a hostile git config"
pass "a user's diff.noprefix, mnemonicPrefix, color and quotePath do not change the output"

# --- edges ---
expect_exit 0 bash "$P" "$R" app-release-2026.01.01 app-release-2026.01.01
section_is "prod settings (azure-pipelines.yml)" "  none"
section_is "other prod parameters (azure-pipelines.yml)" "  none"
section_is "config keys (each needs a prod value or a secret in the prod vault)" "  none"
section_is "health checks (a new one has to pass in production, or the deploy fails)" "  none"
pass "an empty range with clean prod values says none in every section"

expect_exit 0 bash "$P" "$R" main main
has "  BAD:      Added has no usable prod value ('<TODO>'): the build fails and the template writes nothing"
pass "an unusable prod value is reported even when the range is empty"

expect_exit 0 bash "$P" "$R" app-release-2026.01.01 main --pipeline-file missing.yml
has "  missing.yml not found at main: nothing checked (pass --pipeline-file)"
pass "--pipeline-file naming a file that is not there says nothing was checked"

git -C "$R" checkout -q -b side app-release-2026.01.01
echo side >> "$R/App/HealthChecks/Readiness.cs"; commit_all side
git -C "$R" tag side-tag
git -C "$R" checkout -q main
expect_exit 0 bash "$P" "$R" side-tag main
has "WARNING: side-tag is not an ancestor of main, so this compares unrelated trees: check the range"
pass "a from-ref off main's history is warned about"

R="$TMP_ROOT/iis"
new_repo "$R"
printf 'stages:\n- stage: DeployProd\n  variables:\n  - group: vg-app-p-26\n' > "$R/azure-pipelines.yml"
commit_all one; git -C "$R" tag base
echo more >> "$R/azure-pipelines.yml"; commit_all two
expect_exit 0 bash "$P" "$R" base main
has "  no prod: block in azure-pipelines.yml: nothing checked (an app off the App Service template keeps prod config elsewhere)"
has "  nothing checked (see above)"
pass "a pipeline with no prod block says nothing was checked, not none"

echo "all preflight tests passed"
