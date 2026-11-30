#!/usr/bin/env bash
# Smoke test for origin-info.sh: usage error, each remote form start-work recognizes,
# look-alike and malformed URLs, a missing origin, and that the URL (with any
# credentials in it) is never printed.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SUT="$SCRIPT_DIR/origin-info.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

echo "bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
nl='
'

# 1. OriginInfo_TooManyArguments_ExitsWithUsageAndNoUrl
# Arrange
exit_usage=2
secret="s3cr3t-usage"
url="https://someone:$secret@dev.azure.com/o/p/_git/r"
# Act
rc=0
out="$(bash "$SUT" "$url" two 2>/dev/null)" || rc=$?
err="$(bash "$SUT" "$url" two 2>&1 >/dev/null)" || true
# Assert
[ "$rc" -eq "$exit_usage" ] || fail "expected exit $exit_usage for two arguments, got $rc"
[ -z "$out" ] || fail "expected no stdout on a usage error, got: $out"
grep -qF -- "usage: origin-info.sh" <<<"$err" || fail "expected a usage message, got: $err"
grep -qF -- "$secret" <<<"$err" && fail "the usage error printed the URL"
pass "two arguments is a usage error with no stdout and no URL"

# 2. OriginInfo_RemoteForms_ClassifiedWithOrgAndProject
#    Each case is "<url>|<expected output, lines joined by ;>".
# Act / Assert
while IFS='|' read -r url expected; do
    [ -n "$url" ] || continue
    out="$(bash "$SUT" "$url")"
    [ "$out" = "${expected//;/$nl}" ] || fail "for $url expected '$expected', got: ${out//$nl/;}"
done <<'CASES'
https://github.com/TimZander/claude.git|SOURCE=github
git@github.com:TimZander/claude.git|SOURCE=github
ssh://git@ssh.github.com:443/TimZander/claude.git|SOURCE=github
HTTPS://GitHub.COM/TimZander/claude|SOURCE=github
https://dev.azure.com/bgvone/BGV%20Development/_git/Web|SOURCE=ado;ORG=bgvone;PROJECT=BGV Development
https://bgvone@dev.azure.com/bgvone/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://user:p%40ss@word@dev.azure.com/bgvone/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://dev.azure.com:443/bgvone/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://dev.azure.com/bgvone/_git/SameName|SOURCE=ado;ORG=bgvone;PROJECT=SameName
https://dev.azure.com/bgvone/_git/SameName.git|SOURCE=ado;ORG=bgvone;PROJECT=SameName
https://Dev.Azure.com/bgvone/Proj/_git/Repo/|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://dev.azure.com/bgvone/Proj/_git/Repo///|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://dev.azure.com/bgvone/Proj/_git/Repo?path=/x#frag|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://dev.azure.com/bgvone/Proj/_GIT/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
git@ssh.dev.azure.com:v3/bgvone/BGV%20Development/Web|SOURCE=ado;ORG=bgvone;PROJECT=BGV Development
ssh://git@ssh.dev.azure.com/v3/bgvone/Proj/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
ssh://git@ssh.dev.azure.com:22/v3/bgvone/Proj/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
bgvone@vs-ssh.visualstudio.com:v3/bgvone/Proj/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
ssh://bgvone@vs-ssh.visualstudio.com:22/v3/bgvone/Proj/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://bgvone.visualstudio.com/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://bgvone.visualstudio.com:443/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://bgvone.visualstudio.com/DefaultCollection/Proj/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://bgvone.visualstudio.com/DEFAULTCOLLECTION/Proj/_GIT/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Proj
https://bgvone.visualstudio.com/DefaultCollection/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Repo
https://user@bgvone.visualstudio.com/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=Repo
https://dev.azure.com/|SOURCE=ado;ORG=;PROJECT=
https://dev.azure.com/bgvone|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/Proj|SOURCE=ado;ORG=bgvone;PROJECT=
git@ssh.dev.azure.com:v3/bgvone|SOURCE=ado;ORG=bgvone;PROJECT=
git@ssh.dev.azure.com:v3/bgvone/Proj|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/Bad%0AName/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/Bad%0AOrg/Proj/_git/Repo|SOURCE=ado;ORG=;PROJECT=Proj
git@ssh.dev.azure.com:v3/bgvone/Bad%0DName/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/_git/Bad%09Name|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/100%/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/p%zz/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/p%00x/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/a\b/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/a%24b/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://dev.azure.com/bgvone/a%5Bb/_git/Repo|SOURCE=ado;ORG=bgvone;PROJECT=
https://github.example.com/org/repo.git|SOURCE=other
https://bitbucket.org/org/repo.git|SOURCE=other
https://github.com.evil.example/org/repo|SOURCE=other
https://github.com@evil.example/o/r|SOURCE=other
https://evil.example?@github.com/x|SOURCE=other
https://evil.example#@dev.azure.com/o/p/_git/r|SOURCE=other
https://dev.azure.com.evil.example/org/proj/_git/r|SOURCE=other
https://evil.example/dev.azure.com/org/proj/_git/r|SOURCE=other
ssh://git@[::1]:22/repo.git|SOURCE=other
./some/dir:with-colon|SOURCE=other
/srv/git/repo.git|SOURCE=other
CASES
pass "remote forms, look-alikes and malformed names are classified"

# 3. OriginInfo_ControlCharacterInUrl_ClassifiedAsOther
# Arrange
cr="$(printf '\r')"
for url in "https://github.com/o/r${nl}https://evil.example" "https://dev.azure.com/o/p/_git/r${cr}"; do
    # Act
    out="$(bash "$SUT" "$url")"
    # Assert
    [ "$out" = "SOURCE=other" ] || fail "expected SOURCE=other for a URL with a control character, got: $out"
done
pass "a URL with a newline or CR is classified as other"

# 4. OriginInfo_CredentialsInUrl_NeverPrinted
# Arrange
secret="s3cr3t-token"
user="someone-secret-user"
# Act / Assert
for url in "https://$user:$secret@dev.azure.com/bgvone/Proj/_git/Repo" \
           "ssh://$user:$secret@ssh.dev.azure.com/v3/bgvone/Proj/Repo" \
           "$user@ssh.dev.azure.com:v3/bgvone/Proj/Repo" \
           "https://$user:$secret@bitbucket.org/o/r.git"; do
    out="$(bash "$SUT" "$url" 2>&1)"
    grep -qF -- "$secret" <<<"$out" && fail "the token in the URL was printed"
    grep -qF -- "$user" <<<"$out" && fail "the user name in the URL was printed"
done
pass "credentials in https, ssh, scp-like and other URLs are never printed"

# 5. OriginInfo_EmptyArgument_ReportsNone
# Act
out="$(bash "$SUT" '')"
# Assert
[ "$out" = "SOURCE=none" ] || fail "expected SOURCE=none for an empty argument, got: $out"
pass "an empty argument reports SOURCE=none"

# 6. OriginInfo_NoOriginRemote_ReportsNone
# Arrange
repo="$TMP_ROOT/no-origin"
git init -q "$repo"
# Act
out="$( cd "$repo" && bash "$SUT" )"
# Assert
[ "$out" = "SOURCE=none" ] || fail "expected SOURCE=none without an origin, got: $out"
pass "a repository with no origin reports SOURCE=none"

# 7. OriginInfo_NotARepository_ReportsNone
# Arrange
plain="$TMP_ROOT/plain-dir"
mkdir -p "$plain"
# Act
out="$( cd "$plain" && GIT_CEILING_DIRECTORIES="$TMP_ROOT" bash "$SUT" )"
# Assert
[ "$out" = "SOURCE=none" ] || fail "expected SOURCE=none outside a repository, got: $out"
pass "a directory that is not a repository reports SOURCE=none"

# 8. OriginInfo_NoArgument_ReadsOriginRemote
# Arrange
repo="$TMP_ROOT/with-origin"
git init -q "$repo"
( cd "$repo" && git remote add origin "https://dev.azure.com/bgvone/Proj/_git/Repo" )
expected="SOURCE=ado${nl}ORG=bgvone${nl}PROJECT=Proj"
# Act
out="$( cd "$repo" && bash "$SUT" )"
# Assert
[ "$out" = "$expected" ] || fail "expected the origin remote to be read, got: $out"
pass "with no argument the origin remote is read"

echo "all smoke tests passed"
