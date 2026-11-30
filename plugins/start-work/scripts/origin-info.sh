#!/usr/bin/env bash
# Classify a git remote URL for start-work: which source it belongs to and, for Azure
# DevOps, its organization and project.
#
# Usage:
#   origin-info.sh [<remote-url>]
#
# With no argument it reads `git remote get-url origin` in the current directory. An
# empty argument, or no origin, gives SOURCE=none.
#
# Prints exactly these lines on stdout (exit 0):
#   SOURCE=github|ado|other|none
#   ORG=<organization>      (ado only; empty when not found or not a valid name)
#   PROJECT=<project>       (ado only; empty when not found or not a valid name)
#
# The URL itself is never printed, not even in an error: a remote can carry a user
# name and a password or token.
#
# Exit codes: 0 on success (including SOURCE=other and SOURCE=none), 2 for a usage error.

set -euo pipefail
# Compare case-insensitively ([[ == ]], [[ =~ ]] and case): host names, _git and
# DefaultCollection are not case-sensitive. Everything after reading the remote runs
# in this shell with no subprocesses - on Windows each fork is slow.
shopt -s nocasematch

if [ "$#" -gt 1 ]; then
    echo "usage: origin-info.sh [<remote-url>]" >&2
    exit 2
fi

if [ "$#" -eq 1 ]; then
    URL="$1"
else
    URL="$(git remote get-url origin 2>/dev/null || true)"
fi

emit() {
    echo "SOURCE=$1"
    if [ "$1" = "ado" ]; then
        echo "ORG=$2"
        echo "PROJECT=$3"
    fi
    exit 0
}

if [ -z "$URL" ]; then
    emit none
fi

# A URL with a newline, CR, tab or other control character is not parsed.
if [[ $URL =~ [[:cntrl:]] ]]; then
    emit other
fi

# Split into host and path.
#   scheme://[userinfo@]host[:port][/path][?query][#fragment]
#   [userinfo@]host:path            (scp-like, no scheme)
SCHEME_PATTERN='^[A-Za-z][A-Za-z0-9+.-]*://'
if [[ $URL =~ $SCHEME_PATTERN ]]; then
    rest="${URL#*://}"
    # The authority ends at the first "/", "?" or "#" (RFC 3986), so an "@" in a
    # query or fragment cannot move the host.
    authority="${rest%%[/?#]*}"
    path="${rest#"$authority"}"
    path="${path%%[?#]*}"
    # The host follows the last "@" of the authority: everything before it is
    # userinfo (a user name, and possibly a password or token), which may itself
    # contain "@" only percent-encoded.
    host="${authority##*@}"
    case "$host" in
        \[*) emit other ;; # an IPv6 literal is never GitHub or Azure DevOps
    esac
    host="${host%%:*}" # drop a port
else
    case "$URL" in
        *:*) ;;
        *) emit other ;; # no ":" - a local path
    esac
    before="${URL%%:*}"
    case "$before" in
        */*) emit other ;; # git treats a "/" before the first ":" as a local path
    esac
    host="${before##*@}"
    path="${URL#*:}"
fi

path="${path#/}"
while [ "${path%/}" != "$path" ]; do path="${path%/}"; done

# Characters Azure DevOps organization and project names cannot contain, and a "%"
# that is not followed by two hex digits.
BAD_NAME_CHARS='[]['"'"'"$;\/:*?<>|#{}+=,]'
BAD_ESCAPE='%([0-9A-Fa-f][^0-9A-Fa-f]|[^0-9A-Fa-f]|[0-9A-Fa-f]?$)'

# Percent-decode one name into DECODED. DECODED is empty (an unusable name) for a
# malformed or NUL escape, a control character, or a character Azure DevOps names
# cannot contain.
decode() {
    DECODED=""
    local v="$1"
    if [[ $v =~ $BAD_ESCAPE ]] || [[ $v == *%00* ]]; then
        return 0
    fi
    # Double any backslash first, so printf %b decodes only the %XX escapes.
    v="${v//\\/\\\\}"
    printf -v v '%b' "${v//%/\\x}"
    if [ -z "$v" ] || [[ $v =~ [[:cntrl:]] ]] || [[ $v =~ $BAD_NAME_CHARS ]]; then
        return 0
    fi
    DECODED="$v"
}

# The first five path segments, read once (plain variables, not an array: an empty
# array under `set -u` fails on bash 3.2, which macOS ships).
IFS='/' read -r p0 p1 p2 p3 p4 _ <<<"$path" || true

# "v3/<org>/<project>/<repo>" (the Azure DevOps SSH form). The organization is kept
# even when the project or repository is missing.
ado_ssh() {
    local org
    if [ "$p0" != "v3" ] || [ -z "$p1" ]; then
        emit ado "" ""
    fi
    decode "$p1"; org="$DECODED"
    if [ -n "$p2" ] && [ -n "$p3" ]; then
        decode "$p2"
        emit ado "$org" "$DECODED"
    fi
    emit ado "$org" ""
}

# "[DefaultCollection/][<project>/]_git/<repo>" after the organization; with no
# project segment the project has the repository's name.
ado_git_path() { # $1 org, $2-$5 the next path segments
    local org a="${2:-}" b="${3:-}" c="${4:-}" d="${5:-}"
    decode "$1"; org="$DECODED"
    if [[ $a == defaultcollection ]]; then
        a="$b"; b="$c"; c="$d"
    fi
    if [ -n "$a" ] && [[ $a != _git ]] && [[ $b == _git ]] && [ -n "$c" ]; then
        decode "$a"
        emit ado "$org" "$DECODED"
    fi
    if [[ $a == _git ]] && [ -n "$b" ]; then
        decode "${b%.git}"
        emit ado "$org" "$DECODED"
    fi
    emit ado "$org" ""
}

case "$host" in
    github.com | ssh.github.com)
        emit github
        ;;
    ssh.dev.azure.com | vs-ssh.visualstudio.com)
        ado_ssh
        ;;
    dev.azure.com)
        if [ -z "$p0" ]; then
            emit ado "" ""
        fi
        ado_git_path "$p0" "$p1" "$p2" "$p3" "$p4"
        ;;
    *.visualstudio.com)
        # The organization is the first label of <org>.visualstudio.com.
        ado_git_path "${host%%.*}" "$p0" "$p1" "$p2" "$p3"
        ;;
    *)
        emit other
        ;;
esac
