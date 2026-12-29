#!/usr/bin/env bash
set -uo pipefail

# test_lib-remote.sh — unit tests for lib-remote.sh, the remote and URL parsing
# shared by this plugin's scripts.
#
# The functions take everything as arguments, so this suite needs no git
# fixtures, no network and no CLI stubs, and runs in about a second.
# test_resolve-pr.sh exercises the same code end to end through the resolver;
# it is too slow (git repos per case) to enumerate every branch, so the
# function-level cases live here.
#
# Run: bash test_lib-remote.sh

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
LIB="$SCRIPT_DIR/lib-remote.sh"

PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }

assert_out() {
    local expected="$1" actual="$2" label="$3"
    if [[ "$actual" == "$expected" ]]; then ok; else
        bad "$label: expected '$expected', got '$actual'"
    fi
}

assert_rc() {
    local expected="$1" actual="$2" label="$3"
    if [[ "$actual" == "$expected" ]]; then ok; else
        bad "$label: expected exit $expected, got $actual"
    fi
}

echo "test_lib-remote.sh"

# ── The library's own contract ───────────────────────────────────────

# LibRemote_Parses
bash -n "$LIB"
assert_rc 0 $? "lib-remote.sh parses"

# LibRemote_Sourcing_PrintsNothingAndChangesNoShellOption
# Arrange
options_before="$(set +o; shopt -p)"
# Act
source_output="$(. "$LIB" 2>&1)"
# shellcheck source=lib-remote.sh
. "$LIB"
options_after="$(set +o; shopt -p)"
# Assert
assert_out "" "$source_output" "sourcing prints nothing"
assert_out "$options_before" "$options_after" "sourcing changes no shell option"

# ── host_kind ────────────────────────────────────────────────────────
# Each entry is `<expected>|<remote>`.
host_kind_cases=(
    "github|https://github.com/TimZander/claude.git"
    "github|git@github.com:TimZander/claude.git"
    "github|ssh://git@ssh.github.com:443/TimZander/claude.git"
    "github|https://WWW.GitHub.com/TimZander/claude.git"
    "github|https://user:p%2Fw@github.com/TimZander/claude.git"
    "azdo|https://dev.azure.com/contoso/P/_git/R"
    "azdo|git@ssh.dev.azure.com:v3/contoso/P/R"
    "azdo|https://contoso.visualstudio.com/P/_git/R"
    "azdo|https://me%40corp.com@dev.azure.com/contoso/P/_git/R"
    "unknown|"
    "unknown|https://gitlab.com/me/github.com-mirror.git"
    "unknown|https://evil.example/x@dev.azure.com/contoso/P/_git/R"
    "unknown|https://evil.example#@dev.azure.com/contoso/P/_git/R"
    "unknown|https://evil.example\@dev.azure.com/contoso/P/_git/R"
    "unknown|https://a@b@dev.azure.com/contoso/P/_git/R"
    "unknown|ssh://me%40corp@ssh.dev.azure.com/v3/contoso/P/R"
    "unknown|file://dev.azure.com/contoso/P/_git/R"
    "unknown|evil::https://dev.azure.com/contoso/P/_git/R"
    "unknown|dev.azure.com::contoso/P/_git/R"
    "unknown|https://github.com.evil.example/TimZander/claude.git"
    "unknown|ssh://git@github.com:abc/TimZander/claude.git"
)
for entry in "${host_kind_cases[@]}"; do
    expected="${entry%%|*}"
    remote="${entry#*|}"
    assert_out "$expected" "$(host_kind "$remote")" "host_kind '$remote'"
done

# ── split_remote ─────────────────────────────────────────────────────
# Each entry is `<host>|<path>|<remote>`; a refused remote has both empty.
split_cases=(
    "github.com|TimZander/claude.git|https://github.com/TimZander/claude.git"
    "github.com|TimZander/claude.git|git@github.com:TimZander/claude.git"
    "dev.azure.com|contoso/P/_git/R|https://dev.azure.com:443/contoso/P/_git/R"
    "ssh.dev.azure.com|v3/contoso/P/R|ssh://git@ssh.dev.azure.com:22/v3/contoso/P/R"
    "github.com|TimZander/claude/tree/main/@types|https://github.com/TimZander/claude/tree/main/@types"
    "||https://evil.example?@dev.azure.com/contoso/P/_git/R"
    "||https://[::1]/x"
    "||/srv/repo.git"
    "||evil/x@ssh.dev.azure.com:v3/contoso/P/R"
)
for entry in "${split_cases[@]}"; do
    expected_host="${entry%%|*}"
    rest="${entry#*|}"
    expected_path="${rest%%|*}"
    remote="${rest#*|}"
    _remote_host="unset"; _remote_path="unset"
    split_remote "$remote"
    assert_out "$expected_host" "$_remote_host" "split_remote host of '$remote'"
    assert_out "$expected_path" "$_remote_path" "split_remote path of '$remote'"
done
unset _remote_host _remote_path

# ── ado_org_url / ado_org_name ───────────────────────────────────────
# Each entry is `<expected org URL, empty when refused>|<remote>`.
ado_cases=(
    "https://dev.azure.com/contoso|https://dev.azure.com/contoso/P/_git/R"
    "https://dev.azure.com/CONTOSO|https://dev.azure.com/CONTOSO/P/_git/R"
    "https://dev.azure.com/contoso|git@ssh.dev.azure.com:v3/contoso/P/R"
    "https://dev.azure.com/contoso|git@vs-ssh.visualstudio.com:v3/contoso/P/R"
    "https://contoso.visualstudio.com|https://contoso.visualstudio.com/P/_git/R"
    "|https://dev.azure.com/attacker.example#/x.visualstudio.com/_git/r"
    "|https://dev.azure.com/attacker.example/x.visualstudio.com/_git/r"
    "|git@ssh.dev.azure.com:contoso/P/R"
    "|git@SSH.DEV.AZURE.COM:V3/contoso/P/R"
    "|https://a.b.visualstudio.com/P/_git/R"
    "|https://github.com/TimZander/claude.git"
)
for entry in "${ado_cases[@]}"; do
    expected="${entry%%|*}"
    remote="${entry#*|}"
    actual=$(ado_org_url "$remote"); rc=$?
    assert_out "$expected" "$actual" "ado_org_url '$remote'"
    if [[ -z "$expected" ]]; then assert_rc 1 "$rc" "ado_org_url refuses '$remote'"; fi
done
assert_out "contoso" "$(ado_org_name 'https://contoso.visualstudio.com/P/_git/R')" "ado_org_name of a legacy host"

# ── ado_url_org ──────────────────────────────────────────────────────
assert_out "contoso" "$(ado_url_org 'https://DEV.AZURE.COM/ConToso/x')" "ado_url_org lowercases a dev.azure.com URL"
assert_out "contoso" "$(ado_url_org 'https://contoso.visualstudio.com')" "ado_url_org reads a legacy host"
for foreign in "https://dev.azure.com.evil.example/contoso" "http://dev.azure.com/contoso" "https://evil.example/?u=https://dev.azure.com/contoso" ""; do
    ado_url_org "$foreign" >/dev/null; rc=$?
    assert_rc 1 "$rc" "ado_url_org refuses '$foreign'"
done

# ── url_owner_repo / origin_repo_name ────────────────────────────────
assert_out "TimZander/claude" "$(url_owner_repo 'https://github.com//TimZander/claude.git')" "url_owner_repo collapses a doubled slash"
assert_out "TimZander/claude" "$(url_owner_repo 'https://github.com/TimZander/claude.git?x=1')" "url_owner_repo drops a query"
for unsafe in "https://github.com/git@127.0.0.1:o/r" "https://github.com/a:b/r.git" "https://github.com/../r.git" "https://github.com/onlyowner" ""; do
    url_owner_repo "$unsafe" >/dev/null; rc=$?
    assert_rc 1 "$rc" "url_owner_repo refuses '$unsafe'"
done
assert_out "My Repo" "$(origin_repo_name 'https://dev.azure.com/o/P/_git/My%20Repo')" "origin_repo_name decodes %XX"
assert_out "ContosoCore" "$(origin_repo_name 'https://dev.azure.com/o/P/_git/ContosoCore#frag')" "origin_repo_name drops a fragment"
origin_repo_name "" >/dev/null; rc=$?
assert_rc 1 "$rc" "origin_repo_name refuses an empty remote"

# ── redact_remote ────────────────────────────────────────────────────
assert_out "https://***@github.com/o/r" "$(redact_remote 'https://user:tok@github.com/o/r')" "redact_remote replaces userinfo"
assert_out "https://github.com/a@b" "$(redact_remote 'https://github.com/a@b')" "redact_remote leaves an @ in the path"
assert_out "https://gitlab.com/x.git" "$(redact_remote 'https://gitlab.com/x.git')" "redact_remote leaves a remote without userinfo"

# ── equals_ignoring_case / host_matches keep nocasematch as it was ───
# Arrange
shopt -u nocasematch
# Act
equals_ignoring_case "ABC" "abc"; rc=$?
# Assert
assert_rc 0 "$rc" "equals_ignoring_case ignores case"
if shopt -q nocasematch; then bad "equals_ignoring_case leaves nocasematch off"; else ok; fi
# Arrange
shopt -s nocasematch
# Act
host_matches "x.example" github.com; rc=$?
# Assert
assert_rc 1 "$rc" "host_matches says no to another host"
if shopt -q nocasematch; then ok; else bad "host_matches leaves nocasematch on when it was on"; fi
shopt -u nocasematch

# ── reference_scope / urls_same_scope ────────────────────────────────
origin_gh="https://github.com/TimZander/claude.git"
origin_ado="https://dev.azure.com/contoso/P/_git/R"
assert_out "github.com/TimZander/claude" "$(reference_scope 'https://www.github.com/TimZander/claude/issues/1' github)" "reference_scope normalizes www.github.com"
assert_out "contoso" "$(reference_scope 'https://contoso.visualstudio.com/P/_workitems/edit/1' azdo)" "reference_scope reads the ADO org"
# Each entry is `<expected rc>|<kind>|<origin>|<reference>`.
scope_cases=(
    "0|github|$origin_gh|https://github.com/timzander/CLAUDE"
    "1|github|$origin_gh|https://github.com/other/repo"
    "1|github|$origin_gh|https://evil.example#@github.com/TimZander/claude"
    "0|azdo|$origin_ado|https://contoso.visualstudio.com/P"
    "1|azdo|$origin_ado|https://dev.azure.com/someone-else/P"
    "2|github||https://github.com/TimZander/claude"
    "2|azdo|https://dev.azure.com/attacker.example#/x.visualstudio.com/_git/r|https://dev.azure.com/contoso/P"
)
for entry in "${scope_cases[@]}"; do
    IFS='|' read -r expected kind against ref <<< "$entry"
    urls_same_scope "$ref" "$against" "$kind"; rc=$?
    assert_rc "$expected" "$rc" "urls_same_scope '$ref' vs '$against' ($kind)"
done

echo
echo "  $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
