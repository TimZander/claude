#!/usr/bin/env bash
# Tests for fetch-story.sh.
# Invoke: bash plugins/deep-review/scripts/test_fetch-story.sh
#
# Each test is a function named FetchStory_<Scenario>_<ExpectedBehavior>, with
# its constants declared at its top and Arrange / Act / Assert sections.
#
# `az` and `gh` are STUBBED on PATH; a sentinel asserts the stubs, not the live
# CLIs, are in use. The stubs record argv ONE ARGUMENT PER LINE, ending each
# call with `--end--`, so a repeated `--org` shows up as a second matching line
# and an option's value can be read as the line after it. By default they
# answer with canned fields joined by the separator they find in the --query /
# --jq argument, echoing back the requested number; STUB_* variables override
# each field (printf %b, so \n works).
#
# With STUB_EVAL=1 they instead EVALUATE the script's real JMESPath query
# (python3 with the jmespath module) or jq program (jq) against a recorded JSON
# answer in STUB_JSON. Those tests are skipped, and named as skipped, when the
# tool is missing; CI installs both on Linux.
#
# NOT covered: live az/gh authentication and network behaviour.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SCRIPT_DIR/fetch-story.sh"

fail=0
pass=0
skipped=()
skip_count=0

TEST_TMPDIR=""
cleanup_tmpdir() { if [ -n "$TEST_TMPDIR" ]; then rm -rf "$TEST_TMPDIR"; fi; }
trap cleanup_tmpdir EXIT
trap 'cleanup_tmpdir; exit 130' INT
trap 'cleanup_tmpdir; exit 143' TERM

ok()  { pass=$((pass + 1)); echo "  PASS $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

assert_eq() {
    if [ "$1" = "$2" ]; then ok "$3"; else bad "$3: want '$1', got '$2'"; fi
}
assert_contains() {
    case "$2" in
        *"$1"*) ok "$3" ;;
        *) bad "$3: missing '$1'"; echo "    got: $2" ;;
    esac
}
assert_not_contains() {
    case "$2" in
        *"$1"*) bad "$3: unexpectedly contains '$1'"; echo "    got: $2" ;;
        *) ok "$3" ;;
    esac
}
# Exact whole-line match; a substring test would let ID=51 pass for ID=5.
has_line() {
    case "
$2
" in
        *"
$1
"*) return 0 ;;
    esac
    return 1
}
assert_line() {
    if has_line "$1" "$2"; then ok "$3"; else bad "$3: no line equal to '$1'"; echo "    got: $2"; fi
}
assert_no_line() {
    if has_line "$1" "$2"; then bad "$3: unexpected line '$1'"; else ok "$3"; fi
}
assert_empty() {
    if [ -z "$1" ]; then ok "$2"; else bad "$2: expected empty, got: $1"; fi
}

# A broken matcher passes everything, so the matcher is tested first.
Matchers_SelfTest_LineMatchIsExact() {
    # Arrange
    local -r lines=$'a\nb\nc'
    # Act / Assert
    assert_line "b" "$lines" "Matchers_SelfTest_LineMatchIsExact: interior line found"
    assert_no_line "ID=5" "ID=51" "Matchers_SelfTest_LineMatchIsExact: not a substring match"
}

TEST_TMPDIR=$(mktemp -d) || { echo "mktemp -d failed" >&2; exit 1; }
[ -n "$TEST_TMPDIR" ] || { echo "mktemp -d returned empty" >&2; exit 1; }

STUB_DIR="$TEST_TMPDIR/bin"
ARGS_FILE="$TEST_TMPDIR/args"
mkdir -p "$STUB_DIR"

# ── Stubs ────────────────────────────────────────────────────────────
#   STUB_MODE=fail     the CLI's own error on stderr, exit 1
#   STUB_MODE=empty    exit 0 with no output
#   STUB_MODE=short    exit 0 with one field too few
#   STUB_MODE=extra    a field containing this run's separator
#   STUB_NO_NL=1       no trailing newline
#   STUB_ID / STUB_URL / STUB_TITLE / STUB_DESC / ... override one field

cat > "$STUB_DIR/az" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "--stub-sentinel" ]; then echo "STUB-AZ"; exit 0; fi
for a in "$@"; do printf '%s\n' "$a"; done >> "$STUB_ARGS_FILE"
echo "--end--" >> "$STUB_ARGS_FILE"
query=""; id=""; prev=""
for a in "$@"; do
    [ "$prev" = "--query" ] && query="$a"
    [ "$prev" = "--id" ] && id="$a"
    prev="$a"
done
if [ -n "${STUB_EVAL:-}" ]; then
    python3 - "$query" "$STUB_JSON" <<'PY' || exit 1
import json, sys, jmespath
r = jmespath.search(sys.argv[1], json.load(open(sys.argv[2])))
sys.stdout.write(r + "\r\n")
PY
    exit 0
fi
sep="${query#join(\'}"; sep="${sep%%\'*}"
case "${STUB_MODE:-ok}" in
    fail) echo "ERROR: TF401232: Work item $id does not exist, or you do not have permissions to read it." >&2; exit 1 ;;
    empty) exit 0 ;;
esac
id="${STUB_ID-$id}"
f1="${STUB_URL-https://dev.azure.com/${STUB_ORG:-myorg}/0f1e/_apis/wit/workItems/$id}"
fields=("$id" "$f1" "${STUB_TYPE-User Story}" "${STUB_STATE-Active}" \
    "${STUB_TITLE-Widget works}" "${STUB_DESC-<div>Make the widget work.</div>}" \
    "${STUB_AC-<ul><li>It works</li></ul>}" "${STUB_REPRO-}")
[ "${STUB_MODE:-ok}" = short ] && unset 'fields[7]'
[ "${STUB_MODE:-ok}" = extra ] && fields[5]="a${sep}b"
out=""; n=0
for f in "${fields[@]}"; do
    [ "$n" -gt 0 ] && out="$out$sep"
    out="$out$(printf '%b' "$f")"; n=$((n + 1))
done
# CRLF, as az writes on Windows.
if [ -n "${STUB_NO_NL:-}" ]; then printf '%s' "$out"; else printf '%s\r\n' "$out"; fi
STUB

cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "--stub-sentinel" ]; then echo "STUB-GH"; exit 0; fi
for a in "$@"; do printf '%s\n' "$a"; done >> "$STUB_ARGS_FILE"
echo "--end--" >> "$STUB_ARGS_FILE"
jq=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && jq="$a"; prev="$a"; done
num="$3"
if [ -n "${STUB_EVAL:-}" ]; then
    jq -r "$jq" < "$STUB_JSON" || exit 1
    exit 0
fi
sep="${jq##*join(\"}"; sep="${sep%%\"*}"
case "${STUB_MODE:-ok}" in
    fail) echo "GraphQL: Could not resolve to an issue or pull request with the number of $num." >&2; exit 1 ;;
    empty) exit 0 ;;
esac
num="${STUB_ID-$num}"
fields=("$num" "${STUB_URL-https://github.com/${STUB_REPO:-octo/widgets}/issues/$num}" \
    "${STUB_STATE-OPEN}" "${STUB_TITLE-Widget works}" "${STUB_LABELS-bug\np1}" \
    "${STUB_DESC-Make the widget work.}" "${STUB_COMMENTS-@alice (2026-12-01T00:00:00Z):\nAC: it works}")
[ "${STUB_MODE:-ok}" = short ] && unset 'fields[6]'
[ "${STUB_MODE:-ok}" = extra ] && fields[5]="a${sep}b"
out=""; n=0
for f in "${fields[@]}"; do
    [ "$n" -gt 0 ] && out="$out$sep"
    out="$out$(printf '%b' "$f")"; n=$((n + 1))
done
if [ -n "${STUB_NO_NL:-}" ]; then printf '%s' "$out"; else printf '%s\n' "$out"; fi
STUB

chmod +x "$STUB_DIR/az" "$STUB_DIR/gh"
export PATH="$STUB_DIR:$PATH"
export STUB_ARGS_FILE="$ARGS_FILE"

if [ "$(az --stub-sentinel)" != "STUB-AZ" ] || [ "$(gh --stub-sentinel)" != "STUB-GH" ]; then
    echo "FATAL: the az/gh stubs are not first on PATH; refusing to run against live CLIs." >&2
    exit 1
fi

# A PATH holding only what the script needs besides the CLI under test.
NOCLI_DIR="$TEST_TMPDIR/nocli"
mkdir -p "$NOCLI_DIR"
for t in bash git dirname mktemp rm sed cat grep tr; do
    p=$(command -v "$t") && ln -s "$p" "$NOCLI_DIR/$t" 2>/dev/null
done
# Git Bash's `ln -s` copies the file, and a copied bash.exe cannot load its
# DLLs once PATH holds only this directory, so it exits 127 before the script
# under test runs. Where the trimmed PATH cannot even start bash and git, the
# missing-CLI tests are skipped, and named as skipped, rather than failed.
NOCLI_UNUSABLE=""
if ! PATH="$NOCLI_DIR" "$NOCLI_DIR/bash" -c 'git --version' >/dev/null 2>&1; then
    NOCLI_UNUSABLE="bash and git do not start from a PATH holding only linked copies"
fi

# skip_without_nocli <test name>: returns 0 (and records the skip) when the
# trimmed PATH is unusable here.
skip_without_nocli() {
    [ -n "$NOCLI_UNUSABLE" ] || return 1
    skipped[skip_count]="$1 ($NOCLI_UNUSABLE)"; skip_count=$((skip_count + 1))
    return 0
}

# ── Fixture and runner ───────────────────────────────────────────────
REPO="$TEST_TMPDIR/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q

set_origin() {
    git -C "$REPO" remote remove origin >/dev/null 2>&1 || true
    if [ -n "$1" ]; then git -C "$REPO" remote add origin "$1"; fi
}

OUT=""
ERR=""
RC=0
run() {
    : > "$ARGS_FILE"
    RC=0
    OUT=$(cd "$REPO" && bash "$SCRIPT" "$@" 2>"$TEST_TMPDIR/err") || RC=$?
    ERR=$(cat "$TEST_TMPDIR/err")
}
calls() { grep -c -x -- '--end--' "$ARGS_FILE" 2>/dev/null || true; }
count_arg() { grep -c -x -- "$1" "$ARGS_FILE" 2>/dev/null || true; }
# The argument recorded right after the first occurrence of $1.
arg_after() {
    local prev="" line
    while IFS= read -r line; do
        if [ "$prev" = "$1" ]; then printf '%s' "$line"; return 0; fi
        prev="$line"
    done < "$ARGS_FILE"
    return 1
}
# The separator the script put in this call's query or jq program.
recorded_sep() {
    local line
    line=$(grep -o '@@FS-[0-9a-f]*@@' "$ARGS_FILE" | head -n 1)
    printf '%s' "$line"
}

# ── Usage ────────────────────────────────────────────────────────────

FetchStory_BadArguments_ExitTwoAndCallNoCli() {
    local -r EXIT_USAGE=2
    local -r NO_CALLS=0
    local args
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    for args in "" "workitem" "workitem 5 extra" "story 5" "workitem 05" "workitem 0" \
                "workitem 5x" "workitem -5" "workitem 12345678901" "workitem --org"; do
        # Act
        # shellcheck disable=SC2086
        run $args
        # Assert
        assert_eq "$EXIT_USAGE" "$RC" "FetchStory_BadArguments_ExitTwoAndCallNoCli: '$args' exit"
        assert_empty "$OUT" "FetchStory_BadArguments_ExitTwoAndCallNoCli: '$args' stdout"
        assert_eq "$NO_CALLS" "$(calls)" "FetchStory_BadArguments_ExitTwoAndCallNoCli: '$args' CLI calls"
    done
}

FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt() {
    local -r EXIT_USAGE=2
    local -r NO_CALLS=0
    local -r INJECTED="5 --org https://attacker.example"$'\e[2J'
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    run workitem "$INJECTED"
    # Assert
    assert_eq "$EXIT_USAGE" "$RC" "FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt: exit"
    assert_eq "$NO_CALLS" "$(calls)" "FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt: no CLI call"
    assert_not_contains "attacker.example" "$ERR" "FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt: value not echoed"
    assert_not_contains $'\e' "$ERR" "FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt: no escape in stderr"
}

FetchStory_TenDigitId_IsAcceptedAndPassedThrough() {
    local -r EXIT_OK=0
    local -r MAX_ID=9999999999
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    run workitem "$MAX_ID"
    # Assert
    assert_eq "$EXIT_OK" "$RC" "FetchStory_TenDigitId_IsAcceptedAndPassedThrough: exit"
    assert_line "ID=$MAX_ID" "$OUT" "FetchStory_TenDigitId_IsAcceptedAndPassedThrough: ID"
    assert_eq "$MAX_ID" "$(arg_after --id)" "FetchStory_TenDigitId_IsAcceptedAndPassedThrough: --id value"
}

# ── Work item: happy paths ───────────────────────────────────────────

FetchStory_WorkItemOnDevAzureCom_PrintsTheStoryFromOriginsOrg() {
    local -r EXIT_OK=0
    local -r ONE=1
    local -r ID=5
    local -r ORG="https://dev.azure.com/myorg"
    local -r T=FetchStory_WorkItemOnDevAzureCom_PrintsTheStoryFromOriginsOrg
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    run workitem "$ID"
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "KIND=workitem" "$OUT" "$T: KIND"
    assert_line "ID=$ID" "$OUT" "$T: ID"
    assert_line "ORG=$ORG" "$OUT" "$T: ORG"
    assert_line "URL=$ORG/0f1e/_apis/wit/workItems/$ID" "$OUT" "$T: URL"
    assert_line "TYPE=User Story" "$OUT" "$T: TYPE"
    assert_line "STATE=Active" "$OUT" "$T: STATE"
    assert_line "TITLE=Widget works" "$OUT" "$T: TITLE"
    assert_line "--- DESCRIPTION ---" "$OUT" "$T: description header"
    assert_line "| <div>Make the widget work.</div>" "$OUT" "$T: description text"
    assert_line "--- ACCEPTANCE CRITERIA ---" "$OUT" "$T: criteria header"
    assert_line "| <ul><li>It works</li></ul>" "$OUT" "$T: criteria text"
    assert_line "--- REPRO STEPS ---" "$OUT" "$T: repro header"
    assert_line "(empty)" "$OUT" "$T: empty repro says so"
    assert_line "--- END ---" "$OUT" "$T: end marker"
    assert_not_contains $'\r' "$OUT" "$T: CRLF stripped"
    assert_empty "$ERR" "$T: stderr"
    assert_eq "$ONE" "$(calls)" "$T: one az call"
    assert_eq "$ONE" "$(count_arg --org)" "$T: exactly one --org"
    assert_eq "$ORG" "$(arg_after --org)" "$T: --org value is origin's org"
    assert_eq "false" "$(arg_after --detect)" "$T: --detect false"
    assert_eq "$ID" "$(arg_after --id)" "$T: --id value"
    assert_eq "boards" "$(head -n 1 "$ARGS_FILE")" "$T: az boards"
}

FetchStory_OtherAdoDialects_DeriveTheMatchingOrgUrl() {
    local -r EXIT_OK=0
    local -r ID=5
    local -r T=FetchStory_OtherAdoDialects_DeriveTheMatchingOrgUrl
    # Arrange / Act / Assert: ssh
    set_origin "git@ssh.dev.azure.com:v3/myorg/Proj/Repo"
    run workitem "$ID"
    assert_eq "$EXIT_OK" "$RC" "$T: ssh exit"
    assert_eq "https://dev.azure.com/myorg" "$(arg_after --org)" "$T: ssh --org"
    # Arrange / Act / Assert: legacy host keeps its form
    set_origin "https://myorg.visualstudio.com/Proj/_git/Repo"
    run workitem "$ID"
    assert_eq "$EXIT_OK" "$RC" "$T: legacy exit"
    assert_eq "https://myorg.visualstudio.com" "$(arg_after --org)" "$T: legacy --org"
    # Arrange / Act / Assert: case differs between origin and answer
    set_origin "https://MyOrg@dev.azure.com/MyOrg/Proj/_git/Repo"
    run workitem "$ID"
    assert_eq "$EXIT_OK" "$RC" "$T: org case ignored"
}

FetchStory_AnswerInTheOtherDialect_IsTheSameOrg() {
    local -r EXIT_OK=0
    local -r ID=5
    local -r T=FetchStory_AnswerInTheOtherDialect_IsTheSameOrg
    # Arrange
    set_origin "https://myorg.visualstudio.com/Proj/_git/Repo"
    # Act
    STUB_URL="https://dev.azure.com/myorg/0f1e/_apis/wit/workItems/$ID" run workitem "$ID"
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: legacy origin, dev.azure.com answer"
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_URL="https://MyOrg.visualstudio.com/_apis/wit/workItems/$ID" run workitem "$ID"
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: dev.azure.com origin, legacy answer"
}

# ── Work item: refusals ──────────────────────────────────────────────

FetchStory_ForeignOrSpoofedOrigin_IsRefusedBeforeAnyCall() {
    local -r EXIT_FAILURE=1
    local -r NO_CALLS=0
    local -r T=FetchStory_ForeignOrSpoofedOrigin_IsRefusedBeforeAnyCall
    local remote
    for remote in \
        "https://github.com/octo/widgets.git" \
        "https://gitlab.com/myorg/dev.azure.com" \
        "https://dev.azure.com.attacker.example/myorg/Proj/_git/Repo" \
        "https://dev.azure.com\\@attacker.example/myorg/Proj/_git/Repo" \
        "https://dev.azure.com/attacker.example#/x.visualstudio.com/Proj" \
        "ssh://a?@attacker.example/v3/myorg/Proj/Repo" \
        "file:///srv/dev.azure.com/myorg/Proj"; do
        # Arrange
        set_origin "$remote"
        # Act
        run workitem 5
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: $remote exit"
        assert_empty "$OUT" "$T: $remote stdout"
        assert_eq "$NO_CALLS" "$(calls)" "$T: $remote no az call"
    done
}

FetchStory_CredentialBearingOrigin_IsRedactedInTheError() {
    local -r EXIT_FAILURE=1
    local -r SECRET="s3cret-token"
    # Arrange
    set_origin "https://user:$SECRET@dev.azure.com.attacker.example/myorg/P/_git/R"
    # Act
    run workitem 5
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_CredentialBearingOrigin_IsRedactedInTheError: exit"
    assert_not_contains "$SECRET" "$ERR" "FetchStory_CredentialBearingOrigin_IsRedactedInTheError: redacted"
}

FetchStory_NoOrigin_SaysSoAndCallsNothing() {
    local -r EXIT_FAILURE=1
    local -r NO_CALLS=0
    # Arrange
    set_origin ""
    # Act
    run workitem 5
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_NoOrigin_SaysSoAndCallsNothing: exit"
    assert_contains "no origin" "$ERR" "FetchStory_NoOrigin_SaysSoAndCallsNothing: message"
    assert_eq "$NO_CALLS" "$(calls)" "FetchStory_NoOrigin_SaysSoAndCallsNothing: no call"
}

FetchStory_NotAGitRepository_RelaysGitsError() {
    local -r EXIT_FAILURE=1
    local out rc=0
    # Arrange
    local -r plain="$TEST_TMPDIR/not-a-repo"
    mkdir -p "$plain"
    # Act
    out=$(cd "$plain" && GIT_CEILING_DIRECTORIES="$TEST_TMPDIR" bash "$SCRIPT" workitem 5 2>"$TEST_TMPDIR/err") || rc=$?
    # Assert
    assert_eq "$EXIT_FAILURE" "$rc" "FetchStory_NotAGitRepository_RelaysGitsError: exit"
    assert_empty "$out" "FetchStory_NotAGitRepository_RelaysGitsError: stdout"
    assert_contains "could not read the origin remote" "$(cat "$TEST_TMPDIR/err")" "FetchStory_NotAGitRepository_RelaysGitsError: message"
    assert_contains "not a git repository" "$(cat "$TEST_TMPDIR/err")" "FetchStory_NotAGitRepository_RelaysGitsError: git's own reason"
}

FetchStory_AzFailure_RelaysAzsMessageAndPrintsNothing() {
    local -r EXIT_FAILURE=1
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_MODE=fail run workitem 5
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_AzFailure_RelaysAzsMessageAndPrintsNothing: exit"
    assert_empty "$OUT" "FetchStory_AzFailure_RelaysAzsMessageAndPrintsNothing: stdout"
    assert_contains "TF401232" "$ERR" "FetchStory_AzFailure_RelaysAzsMessageAndPrintsNothing: az's message"
}

FetchStory_MalformedAdoAnswer_IsRefused() {
    local -r EXIT_FAILURE=1
    local -r ID=5
    local -r OTHER_ID=6
    local -r T=FetchStory_MalformedAdoAnswer_IsRefused
    local mode
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    for mode in empty short extra; do
        # Act
        STUB_MODE=$mode run workitem "$ID"
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: $mode exit"
        assert_empty "$OUT" "$T: $mode stdout"
    done
    # Act
    STUB_ID=$OTHER_ID run workitem "$ID"
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "$T: another item's id"
    assert_empty "$OUT" "$T: another item's id stdout"
}

FetchStory_AdoAnswerUrlOutsideOriginsOrg_IsRefused() {
    local -r EXIT_FAILURE=1
    local -r ID=5
    local -r T=FetchStory_AdoAnswerUrlOutsideOriginsOrg_IsRefused
    local url
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    for url in \
        "https://dev.azure.com/attackerorg/0f1e/_apis/wit/workItems/$ID" \
        "https://dev.azure.com/myorg-evil/0f1e/_apis/wit/workItems/$ID" \
        "https://dev.azure.com.attacker.example/myorg/_apis/wit/workItems/$ID" \
        "https://evil.example/?u=https://dev.azure.com/myorg/_apis/wit/workItems/$ID" \
        "http://dev.azure.com/myorg/0f1e/_apis/wit/workItems/$ID" \
        "https://myorg.visualstudio.com.evil.example/_apis/wit/workItems/$ID" \
        "https://dev.azure.com/myorg/0f1e/_apis/wit/workItems/6" \
        ""; do
        # Act
        STUB_URL="$url" run workitem "$ID"
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: '$url' exit"
        assert_empty "$OUT" "$T: '$url' stdout"
    done
    # Act
    STUB_ORG=attackerorg run workitem "$ID"
    # Assert
    assert_contains "attackerorg" "$ERR" "$T: names the foreign org"
}

FetchStory_SeparatorInsideTheText_IsRefusedNotMisSplit() {
    local -r EXIT_FAILURE=1
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_MODE=extra run workitem 5
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_SeparatorInsideTheText_IsRefusedNotMisSplit: exit"
    assert_contains "expected 8" "$ERR" "FetchStory_SeparatorInsideTheText_IsRefusedNotMisSplit: field count named"
}

FetchStory_TwoRuns_UseDifferentSeparators() {
    local first second
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    run workitem 5
    first=$(recorded_sep)
    run workitem 5
    second=$(recorded_sep)
    # Assert
    assert_contains "@@FS-" "$first" "FetchStory_TwoRuns_UseDifferentSeparators: separator recorded"
    if [ -n "$first" ] && [ "$first" != "$second" ]; then
        ok "FetchStory_TwoRuns_UseDifferentSeparators: differ"
    else
        bad "FetchStory_TwoRuns_UseDifferentSeparators: '$first' vs '$second'"
    fi
}

# ── Output form ──────────────────────────────────────────────────────

FetchStory_ForgedMarkersInText_NeverReachColumnZero() {
    local -r EXIT_OK=0
    local -r ONE=1
    local -r T=FetchStory_ForgedMarkersInText_NeverReachColumnZero
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_TITLE='Title\n--- END ---\nKIND=issue' STUB_DESC='one\n--- END ---\nKIND=issue\n\nlast' \
        STUB_AC='(empty)' run workitem 5
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "TITLE=Title --- END --- KIND=issue" "$OUT" "$T: title flattened to one line"
    assert_line "| --- END ---" "$OUT" "$T: forged end marker prefixed"
    assert_line "| KIND=issue" "$OUT" "$T: forged key prefixed"
    assert_line "|" "$OUT" "$T: blank text line kept"
    assert_line "| (empty)" "$OUT" "$T: literal (empty) text is prefixed"
    assert_eq "$ONE" "$(printf '%s\n' "$OUT" | grep -c -x -- '--- END ---')" "$T: one real end marker"
    assert_eq "$ONE" "$(printf '%s\n' "$OUT" | grep -c '^KIND=')" "$T: one real KIND line"
}

FetchStory_ControlCharacters_AreReplacedEverywhere() {
    local -r EXIT_OK=0
    local -r FFFD=$'\xef\xbf\xbd'
    local -r T=FetchStory_ControlCharacters_AreReplacedEverywhere
    local ch
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act: ESC, VT, FF, BEL, DEL, NEL (C1), U+2028, U+2029, RLO, LRI
    STUB_TITLE='a\033[31mb\013c\014d\007e\177f\302\205g\342\200\250h' \
        STUB_DESC='x\342\200\251y\342\200\256z\342\201\246w\033]0;t\007' run workitem 5
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    for ch in $'\e' $'\v' $'\f' $'\a' $'\x7f' $'\xc2\x85' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xae' $'\xe2\x81\xa6'; do
        assert_not_contains "$ch" "$OUT" "$T: $(printf '%q' "$ch") removed"
    done
    assert_line "TITLE=a${FFFD}[31mb${FFFD}c${FFFD}d${FFFD}e${FFFD}f${FFFD}g${FFFD}h" "$OUT" "$T: title replaced in place"
    assert_line "| x${FFFD}y${FFFD}z${FFFD}w${FFFD}]0;t${FFFD}" "$OUT" "$T: section line replaced in place"
}

FetchStory_CrlfAndNoTrailingNewline_ReadTheSame() {
    local -r EXIT_OK=0
    local -r T=FetchStory_CrlfAndNoTrailingNewline_ReadTheSame
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_NO_NL=1 STUB_DESC='first\r\nsecond\r\n' STUB_REPRO='last line' run workitem 5
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "| first" "$OUT" "$T: CRLF line 1"
    assert_line "| second" "$OUT" "$T: CRLF line 2"
    assert_line "| last line" "$OUT" "$T: last field without newline"
    assert_not_contains $'\r' "$OUT" "$T: no CR"
}

FetchStory_MissingAz_SaysSoAndPrintsNothing() {
    local -r EXIT_FAILURE=1
    local out rc=0
    if skip_without_nocli FetchStory_MissingAz_SaysSoAndPrintsNothing; then return 0; fi
    # Arrange
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    out=$(cd "$REPO" && PATH="$NOCLI_DIR" "$NOCLI_DIR/bash" "$SCRIPT" workitem 5 2>"$TEST_TMPDIR/err") || rc=$?
    # Assert
    assert_eq "$EXIT_FAILURE" "$rc" "FetchStory_MissingAz_SaysSoAndPrintsNothing: exit"
    assert_empty "$out" "FetchStory_MissingAz_SaysSoAndPrintsNothing: stdout"
    assert_contains "'az' is required" "$(cat "$TEST_TMPDIR/err")" "FetchStory_MissingAz_SaysSoAndPrintsNothing: message"
}

# ── Issue ────────────────────────────────────────────────────────────

FetchStory_IssueOnGitHub_PrintsTheStoryPinnedToOrigin() {
    local -r EXIT_OK=0
    local -r ONE=1
    local -r ID=7
    local -r T=FetchStory_IssueOnGitHub_PrintsTheStoryPinnedToOrigin
    # Arrange
    set_origin "git@github.com:octo/widgets.git"
    # Act
    run issue "$ID"
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "KIND=issue" "$OUT" "$T: KIND"
    assert_line "ID=$ID" "$OUT" "$T: ID"
    assert_line "REPO=octo/widgets" "$OUT" "$T: REPO"
    assert_line "URL=https://github.com/octo/widgets/issues/$ID" "$OUT" "$T: URL"
    assert_line "STATE=OPEN" "$OUT" "$T: STATE"
    assert_line "TITLE=Widget works" "$OUT" "$T: TITLE"
    assert_line "| Make the widget work." "$OUT" "$T: description"
    assert_line "--- LABELS ---" "$OUT" "$T: labels header"
    assert_line "| bug" "$OUT" "$T: label one per line"
    assert_line "| p1" "$OUT" "$T: second label"
    assert_line "--- COMMENTS ---" "$OUT" "$T: comments header"
    assert_line "| AC: it works" "$OUT" "$T: comment text"
    assert_line "--- END ---" "$OUT" "$T: end marker"
    assert_empty "$ERR" "$T: stderr"
    assert_eq "$ONE" "$(calls)" "$T: one gh call"
    assert_eq "$ONE" "$(count_arg --repo)" "$T: exactly one --repo"
    assert_eq "github.com/octo/widgets" "$(arg_after --repo)" "$T: --repo pins host and origin"
    assert_eq "$ID" "$(arg_after view)" "$T: issue number passed"
}

FetchStory_IssueWithEmptyParts_SaysEmptyForEach() {
    local -r EXIT_OK=0
    local -r EMPTY_SECTIONS=3
    local -r T=FetchStory_IssueWithEmptyParts_SaysEmptyForEach
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_DESC='' STUB_LABELS='' STUB_COMMENTS='' run issue 7
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_eq "$EMPTY_SECTIONS" "$(printf '%s\n' "$OUT" | grep -c -x '(empty)')" "$T: three (empty) lines"
}

FetchStory_ForeignOriginForAnIssue_IsRefusedBeforeAnyCall() {
    local -r EXIT_FAILURE=1
    local -r NO_CALLS=0
    local -r T=FetchStory_ForeignOriginForAnIssue_IsRefusedBeforeAnyCall
    local remote
    for remote in \
        "https://dev.azure.com/myorg/Proj/_git/Repo" \
        "https://github.com.attacker.example/octo/widgets" \
        "https://github.com/git@127.0.0.1:o/r" \
        "https://gitlab.com/octo/github.com"; do
        # Arrange
        set_origin "$remote"
        # Act
        run issue 7
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: $remote exit"
        assert_empty "$OUT" "$T: $remote stdout"
        assert_eq "$NO_CALLS" "$(calls)" "$T: $remote no gh call"
    done
}

FetchStory_GhFailure_RelaysGhsMessageAndPrintsNothing() {
    local -r EXIT_FAILURE=1
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_MODE=fail run issue 7
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_GhFailure_RelaysGhsMessageAndPrintsNothing: exit"
    assert_empty "$OUT" "FetchStory_GhFailure_RelaysGhsMessageAndPrintsNothing: stdout"
    assert_contains "Could not resolve" "$ERR" "FetchStory_GhFailure_RelaysGhsMessageAndPrintsNothing: gh's message"
}

FetchStory_MalformedGhAnswer_IsRefused() {
    local -r EXIT_FAILURE=1
    local -r ID=7
    local -r OTHER_ID=8
    local -r T=FetchStory_MalformedGhAnswer_IsRefused
    local mode
    # Arrange
    set_origin "https://github.com/octo/widgets"
    for mode in empty short extra; do
        # Act
        STUB_MODE=$mode run issue "$ID"
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: $mode exit"
        assert_empty "$OUT" "$T: $mode stdout"
    done
    # Act
    STUB_MODE=extra run issue "$ID"
    # Assert
    assert_contains "expected 7" "$ERR" "$T: field count named"
    # Act
    STUB_ID=$OTHER_ID run issue "$ID"
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "$T: another issue's number"
    assert_empty "$OUT" "$T: another issue's number stdout"
}

FetchStory_PullRequestNumber_IsRefusedAsNotAnIssue() {
    local -r EXIT_FAILURE=1
    local -r ID=7
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_URL="https://github.com/octo/widgets/pull/$ID" run issue "$ID"
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "FetchStory_PullRequestNumber_IsRefusedAsNotAnIssue: exit"
    assert_empty "$OUT" "FetchStory_PullRequestNumber_IsRefusedAsNotAnIssue: stdout"
    assert_contains "is a pull request, not an issue" "$ERR" "FetchStory_PullRequestNumber_IsRefusedAsNotAnIssue: message"
}

FetchStory_IssueUrlInAnotherRepo_NamesTransferAndRename() {
    local -r EXIT_FAILURE=1
    local -r T=FetchStory_IssueUrlInAnotherRepo_NamesTransferAndRename
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_REPO=octo/gadgets run issue 7
    # Assert
    assert_eq "$EXIT_FAILURE" "$RC" "$T: exit"
    assert_empty "$OUT" "$T: stdout"
    assert_contains "octo/gadgets" "$ERR" "$T: names where it went"
    assert_contains "renamed" "$ERR" "$T: names a rename"
    assert_contains "git remote set-url" "$ERR" "$T: says how to fix a rename"
}

FetchStory_UnreadableIssueUrl_IsNotCalledATransfer() {
    local -r EXIT_FAILURE=1
    local -r T=FetchStory_UnreadableIssueUrl_IsNotCalledATransfer
    local url
    # Arrange
    set_origin "https://github.com/octo/widgets"
    for url in "not a url" "" "https://github.com.evil.example/octo/widgets/issues/7" \
               "http://github.com/octo/widgets/issues/7"; do
        # Act
        STUB_URL="$url" run issue 7
        # Assert
        assert_eq "$EXIT_FAILURE" "$RC" "$T: '$url' exit"
        assert_empty "$OUT" "$T: '$url' stdout"
        assert_not_contains "transferred" "$ERR" "$T: '$url' not called a transfer"
    done
}

FetchStory_IssueOwnerCaseDiffers_IsTheSameRepository() {
    local -r EXIT_OK=0
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_REPO=OCTO/Widgets run issue 7
    # Assert
    assert_eq "$EXIT_OK" "$RC" "FetchStory_IssueOwnerCaseDiffers_IsTheSameRepository: exit"
}

FetchStory_MissingGh_SaysSoAndPrintsNothing() {
    local -r EXIT_FAILURE=1
    local out rc=0
    if skip_without_nocli FetchStory_MissingGh_SaysSoAndPrintsNothing; then return 0; fi
    # Arrange
    set_origin "https://github.com/octo/widgets"
    # Act
    out=$(cd "$REPO" && PATH="$NOCLI_DIR" "$NOCLI_DIR/bash" "$SCRIPT" issue 7 2>"$TEST_TMPDIR/err") || rc=$?
    # Assert
    assert_eq "$EXIT_FAILURE" "$rc" "FetchStory_MissingGh_SaysSoAndPrintsNothing: exit"
    assert_empty "$out" "FetchStory_MissingGh_SaysSoAndPrintsNothing: stdout"
    assert_contains "'gh' is required" "$(cat "$TEST_TMPDIR/err")" "FetchStory_MissingGh_SaysSoAndPrintsNothing: message"
}

# ── The real query and program, against recorded answers ────────────

FetchStory_RealJmesPathQuery_ReadsARecordedWorkItem() {
    local -r EXIT_OK=0
    local -r T=FetchStory_RealJmesPathQuery_ReadsARecordedWorkItem
    if ! python3 -c 'import jmespath' >/dev/null 2>&1; then
        skipped[skip_count]="$T (python3 jmespath module not installed)"; skip_count=$((skip_count + 1))
        return 0
    fi
    # Arrange: a Basic-process item (no Acceptance Criteria or Repro Steps
    # field) with a numeric id and non-string fields beside the ones read.
    local -r json="$TEST_TMPDIR/workitem.json"
    cat > "$json" <<'JSON'
{"id": 5, "rev": 3, "url": "https://dev.azure.com/myorg/0f1e/_apis/wit/workItems/5",
 "fields": {"System.Id": 5, "System.WorkItemType": "Issue", "System.State": "To Do",
  "System.Title": "Widget works", "System.Description": "<div>Line 1</div>\n<div>Line 2</div>",
  "System.AssignedTo": {"displayName": "Someone"}}}
JSON
    set_origin "https://dev.azure.com/myorg/Proj/_git/Repo"
    # Act
    STUB_EVAL=1 STUB_JSON="$json" run workitem 5
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "TYPE=Issue" "$OUT" "$T: TYPE"
    assert_line "STATE=To Do" "$OUT" "$T: STATE"
    assert_line "| <div>Line 2</div>" "$OUT" "$T: multi-line description"
    assert_no_line "| null" "$OUT" "$T: absent field is not the text null"
    assert_line "(empty)" "$OUT" "$T: absent criteria are empty"
}

FetchStory_RealJqProgram_ReadsARecordedIssue() {
    local -r EXIT_OK=0
    local -r T=FetchStory_RealJqProgram_ReadsARecordedIssue
    if ! command -v jq >/dev/null 2>&1; then
        skipped[skip_count]="$T (jq not installed)"; skip_count=$((skip_count + 1))
        return 0
    fi
    # Arrange: a null body and a deleted comment author, as the API returns them.
    local -r json="$TEST_TMPDIR/issue.json"
    cat > "$json" <<'JSON'
{"number": 7, "url": "https://github.com/octo/widgets/issues/7", "state": "OPEN",
 "title": "Widget works", "labels": [{"name": "bug"}, {"name": "p 1"}], "body": null,
 "comments": [{"author": null, "createdAt": "2026-12-01T00:00:00Z", "body": "AC: it works\nand more"},
              {"author": {"login": "bob"}, "createdAt": "2026-12-02T00:00:00Z", "body": "+1"}]}
JSON
    set_origin "https://github.com/octo/widgets"
    # Act
    STUB_EVAL=1 STUB_JSON="$json" run issue 7
    # Assert
    assert_eq "$EXIT_OK" "$RC" "$T: exit"
    assert_line "| p 1" "$OUT" "$T: label with a space kept whole"
    assert_line "| @ghost (2026-12-01T00:00:00Z):" "$OUT" "$T: deleted author"
    assert_line "| and more" "$OUT" "$T: multi-line comment"
    assert_line "| @bob (2026-12-02T00:00:00Z):" "$OUT" "$T: second comment"
    assert_no_line "| null" "$OUT" "$T: null body is not the text null"
}

# ── Install integrity ────────────────────────────────────────────────

FetchStory_MissingOrIncompleteLib_ReportsAnIncompleteInstall() {
    local -r EXIT_FAILURE=1
    local -r T=FetchStory_MissingOrIncompleteLib_ReportsAnIncompleteInstall
    local out rc
    # Arrange
    local -r stage="$TEST_TMPDIR/stage"
    mkdir -p "$stage"
    cp "$SCRIPT" "$stage/fetch-story.sh"
    set_origin "https://github.com/octo/widgets"
    # Act
    rc=0; out=$(cd "$REPO" && bash "$stage/fetch-story.sh" issue 7 2>"$TEST_TMPDIR/err") || rc=$?
    # Assert
    assert_eq "$EXIT_FAILURE" "$rc" "$T: missing lib exit"
    assert_empty "$out" "$T: missing lib stdout"
    assert_contains "lib-remote.sh not readable" "$(cat "$TEST_TMPDIR/err")" "$T: missing lib message"
    # Arrange: rename one function so the file still parses but lacks it.
    sed 's/^url_owner_repo() {/renamed_away() {/' "$SCRIPT_DIR/lib-remote.sh" > "$stage/lib-remote.sh"
    # Act
    rc=0; out=$(cd "$REPO" && bash "$stage/fetch-story.sh" issue 7 2>"$TEST_TMPDIR/err") || rc=$?
    # Assert
    assert_eq "$EXIT_FAILURE" "$rc" "$T: incomplete lib exit"
    assert_empty "$out" "$T: incomplete lib stdout"
    assert_contains "does not define 'url_owner_repo'" "$(cat "$TEST_TMPDIR/err")" "$T: incomplete lib message"
}

echo "syntax"
if bash -n "$SCRIPT"; then ok "FetchStory_Syntax_Parses"; else bad "FetchStory_Syntax_Parses"; fi

for t in \
    Matchers_SelfTest_LineMatchIsExact \
    FetchStory_BadArguments_ExitTwoAndCallNoCli \
    FetchStory_IdCarryingAnOrg_IsRefusedWithoutEchoingIt \
    FetchStory_TenDigitId_IsAcceptedAndPassedThrough \
    FetchStory_WorkItemOnDevAzureCom_PrintsTheStoryFromOriginsOrg \
    FetchStory_OtherAdoDialects_DeriveTheMatchingOrgUrl \
    FetchStory_AnswerInTheOtherDialect_IsTheSameOrg \
    FetchStory_ForeignOrSpoofedOrigin_IsRefusedBeforeAnyCall \
    FetchStory_CredentialBearingOrigin_IsRedactedInTheError \
    FetchStory_NoOrigin_SaysSoAndCallsNothing \
    FetchStory_NotAGitRepository_RelaysGitsError \
    FetchStory_AzFailure_RelaysAzsMessageAndPrintsNothing \
    FetchStory_MalformedAdoAnswer_IsRefused \
    FetchStory_AdoAnswerUrlOutsideOriginsOrg_IsRefused \
    FetchStory_SeparatorInsideTheText_IsRefusedNotMisSplit \
    FetchStory_TwoRuns_UseDifferentSeparators \
    FetchStory_ForgedMarkersInText_NeverReachColumnZero \
    FetchStory_ControlCharacters_AreReplacedEverywhere \
    FetchStory_CrlfAndNoTrailingNewline_ReadTheSame \
    FetchStory_MissingAz_SaysSoAndPrintsNothing \
    FetchStory_IssueOnGitHub_PrintsTheStoryPinnedToOrigin \
    FetchStory_IssueWithEmptyParts_SaysEmptyForEach \
    FetchStory_ForeignOriginForAnIssue_IsRefusedBeforeAnyCall \
    FetchStory_GhFailure_RelaysGhsMessageAndPrintsNothing \
    FetchStory_MalformedGhAnswer_IsRefused \
    FetchStory_PullRequestNumber_IsRefusedAsNotAnIssue \
    FetchStory_IssueUrlInAnotherRepo_NamesTransferAndRename \
    FetchStory_UnreadableIssueUrl_IsNotCalledATransfer \
    FetchStory_IssueOwnerCaseDiffers_IsTheSameRepository \
    FetchStory_MissingGh_SaysSoAndPrintsNothing \
    FetchStory_RealJmesPathQuery_ReadsARecordedWorkItem \
    FetchStory_RealJqProgram_ReadsARecordedIssue \
    FetchStory_MissingOrIncompleteLib_ReportsAnIncompleteInstall; do
    echo "$t"
    "$t"
done

echo ""
i=0
while [ "$i" -lt "$skip_count" ]; do
    echo "  SKIPPED ${skipped[i]}"
    i=$((i + 1))
done
echo "fetch-story.sh: $pass passed, $fail failed, $skip_count skipped"
[ "$fail" -eq 0 ]
