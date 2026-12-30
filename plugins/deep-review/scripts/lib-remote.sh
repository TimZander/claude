# shellcheck shell=bash
# lib-remote.sh — git remote and Azure DevOps / GitHub URL parsing, shared by
# this plugin's scripts.
#
# SOURCE this file; do not execute it. It defines functions and nothing else:
# no top-level statements, no shell options, no output. The sourcing script
# owns `set -euo pipefail`; a library that sets shell options changes the
# behaviour of whoever sourced it. It has no shebang and is not executable, so
# it cannot be run by accident.
#
#   SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
#   . "$SCRIPT_DIR/lib-remote.sh"
#
# SCOPE: no function here reads a global. Everything it needs arrives as an
# argument, including the host family, which callers pass to reference_scope
# and urls_same_scope rather than the library reading a `HOST` global. That is
# what makes these safe to share between scripts with no other state in common.
# (split_remote and ado_parse_remote return results through variables the
# CALLER declares `local`; see each.)
#
# It ships inside the deep-review plugin, so sourcing it keeps the plugin
# self-contained. Another plugin cannot source it: plugins are installed
# independently and must stand alone. craft-pr/scripts/create-pr.mjs and
# start-work's origin-info.sh still parse remotes their own way.
#
# CALLING CONSTRAINT: host_matches, equals_ignoring_case and urls_same_scope
# return non-zero to mean "no", not "error". Under `set -e` a BARE call aborts
# the shell, so call them in conditional context (`if f …`, `f … || rc=$?`).

# Does $1 match any of the glob patterns that follow, ignoring case? For host
# names and URL schemes, which are case-insensitive; paths are not, so they
# never go through this. nocasematch is shell-global, so its prior state is
# restored, without a fork.
host_matches() {
    local host="$1" pattern nocase=false matched=1
    shift
    if shopt -q nocasematch; then nocase=true; fi
    shopt -s nocasematch
    for pattern in "$@"; do
        # The pattern is unquoted on purpose: it is a glob such as *.github.com.
        if [[ "$host" == $pattern ]]; then
            matched=0
            break
        fi
    done
    if [[ "$nocase" != true ]]; then shopt -u nocasematch; fi
    return "$matched"
}

# Split a git remote (or a web URL) into its host and its path. Sets the
# caller's `_remote_host` (userinfo and port removed, case kept) and
# `_remote_path` (what follows the host and its separator, '/' or ':'); the
# caller declares both `local`. A remote with no usable host leaves both empty.
#
# Every function in this file that asks "which host, which path" reads this
# parser, and so does resolve-pr.sh's HOST, ORG, GH_SLUG and reference
# locality. Two parsers once disagreed,
# and `https://evil.example/x@dev.azure.com/…` was HOST=azdo to one and
# evil.example to git. (ado_url_org and the PR, work-item and issue patterns
# below parse URLs the user typed, not the origin, and have their own checks.)
#
# It FAILS CLOSED rather than copying any one client's parsing rules, because
# those rules differ between clients and between versions of one client. In
# `https://myorg.visualstudio.com\@evil.example/`, some curl versions read '\'
# as part of the userinfo and connect to evil.example, while others and
# browsers end the host at '\'. In `ssh://a?@evil.example/`, OpenSSH connects
# to evil.example. git percent-decodes ssh:// URLs, and reads `[host]:path` and
# `transport::address` its own way. So a remote has no host here when:
#   - it has a "://" but does not start with an http, https, ssh or git scheme
#     (file://, ext::…, `host:path/https://…`);
#   - the text before the path holds '?', '#', '\', '[' or ']', or more than
#     one '@' (curl rejects a raw '@' in userinfo; OpenSSH takes the last);
#   - the host or port holds a '%', or the userinfo does on anything but an
#     http(s) remote. An http(s) userinfo is percent-encoded by design (Git
#     Credential Manager writes `https://me%40corp.com@dev.azure.com/…`) and
#     the host comes after it, so decoding it cannot move the host; git does
#     decode an ssh:// or scp-style remote before handing it to ssh;
#   - an scp-style remote (user@host:path) has a '/' before its first ':' (git
#     reads it as a local path) or a second ':' right after it (a remote helper);
#   - the host is not letters, digits, '.' and '-', or the port is not digits.
split_remote() {
    local LC_ALL=C url="$1" scheme="" authority userinfo="" port
    _remote_host=""
    _remote_path=""
    if [[ "$url" =~ ^([A-Za-z][A-Za-z0-9+.-]*)://(.*)$ ]]; then
        scheme="${BASH_REMATCH[1]}"
        url="${BASH_REMATCH[2]}"
        host_matches "$scheme" http https ssh git git+ssh ssh+git || return 0
        authority="${url%%/*}"
        _remote_path="${url:${#authority}}"
        _remote_path="${_remote_path#/}"
    elif [[ "$url" == *://* ]]; then
        return 0
    elif [[ "$url" == *:* ]]; then
        authority="${url%%:*}"
        _remote_path="${url#*:}"
        if [[ "$authority" == */* || "$_remote_path" == :* ]]; then
            _remote_path=""
            return 0
        fi
    else
        return 0
    fi
    case "$authority" in
        *[?#]*|*'['*|*']'*|*'\'*|*@*@*)
            _remote_path=""
            return 0 ;;
    esac
    if [[ "$authority" == *@* ]]; then
        userinfo="${authority%@*}"
        authority="${authority##*@}"
    fi
    if [[ "$authority" == *%* ]] \
        || { [[ "$userinfo" == *%* ]] && ! host_matches "$scheme" http https; }; then
        _remote_path=""
        return 0
    fi
    if [[ "$authority" == *:* ]]; then
        port="${authority#*:}"
        authority="${authority%%:*}"
        if [[ ! "$port" =~ ^[0-9]*$ ]]; then
            _remote_path=""
            return 0
        fi
    fi
    if [[ ! "$authority" =~ ^[A-Za-z0-9.-]+$ ]]; then
        _remote_path=""
        return 0
    fi
    _remote_host="$authority"
}

# A remote as safe to print: userinfo, which can hold a token, is replaced.
redact_remote() {
    local LC_ALL=C
    if [[ "$1" =~ ^([A-Za-z][A-Za-z0-9+.-]*://)[^/]*@(.*)$ ]]; then
        printf '%s***@%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
        printf '%s' "$1"
    fi
}

# Classify a remote as github|azdo|unknown, by its parsed host (see
# split_remote): never as a substring of the whole URL, which misclassifies
# e.g. https://gitlab.com/me/github.com-mirror.git. `unknown` covers no remote,
# another host, and a remote split_remote refuses. It is not an error here:
# only operations that reach a PR or work-item API need a known host, so that
# requirement belongs at those call sites.
host_kind() {
    local _remote_host _remote_path
    split_remote "$1"
    if host_matches "$_remote_host" github.com '*.github.com'; then
        printf 'github'
    elif host_matches "$_remote_host" dev.azure.com ssh.dev.azure.com '*.visualstudio.com'; then
        printf 'azdo'
    else
        printf 'unknown'
    fi
}

# The organization an Azure DevOps URL names, lowercased. Unlike
# ado_org_name below, which accepts every git remote dialect, this reads only
# web URLs (a server response, or the org URL built from a remote), so the
# scheme and host must be exactly dev.azure.com or
# <org>.visualstudio.com. A lookalike host, an org that only starts with the
# expected name, or a query string mentioning dev.azure.com does not count.
ado_url_org() {
    local LC_ALL=C url
    url=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    if [[ "$url" =~ ^https://dev\.azure\.com/([a-z0-9_-]+)(/|$) ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    elif [[ "$url" =~ ^https://([a-z0-9_-]+)\.visualstudio\.com(/|$) ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        return 1
    fi
}

# Case-insensitive string equality, without lowercasing.
#
# An earlier version ran both operands through `printf | tr`. That is one FORK
# PER CALL, and locality is checked up to three times per invocation — on Git
# Bash, where process creation is expensive, it added minutes to the test suite.
# `nocasematch` does the same job in-process. It is a shell-global option, so
# its prior state is restored, as in host_matches; `$(shopt -p)` would fork.
equals_ignoring_case() {
    local nocase=false equal=1
    if shopt -q nocasematch; then nocase=true; fi
    shopt -s nocasematch
    if [[ "$1" == "$2" ]]; then equal=0; fi
    if [[ "$nocase" != true ]]; then shopt -u nocasematch; fi
    return "$equal"
}

# The ADO organization a remote names. Sets the caller's `_ado_org` (cased as
# the remote writes it) and `_ado_legacy` (true for <org>.visualstudio.com); the
# caller declares both `local`. Returns 1, with `_ado_org` empty, when the remote
# names no ADO organization.
#
# The org is read only from where the parsed host keeps it, never by searching
# the whole URL. Searching is how
# `https://dev.azure.com/attacker.example#/x.visualstudio.com/…` once produced
# the org URL `https://attacker.example#.visualstudio.com`: one pattern took the
# org from the dev.azure.com part, another chose the visualstudio.com form from
# text further along, and the result named a host outside Azure DevOps that
# every az call then sent the token to.
#
# The org is one path segment (or host label) of letters, digits, '_' and '-'
# and nothing else, so it cannot carry a host, a '#', a '?' or a newline into
# the org URL or the KEY=value output. A real ADO org name never needs more.
ado_parse_remote() {
    # The C locale keeps [A-Za-z] to ASCII (see is_plain_branch).
    local LC_ALL=C _remote_host _remote_path
    _ado_org=""
    _ado_legacy=false
    split_remote "$1"
    # vs-ssh is tested before *.visualstudio.com: it is the legacy SSH endpoint,
    # not an org named "vs-ssh", and its org URL is the dev.azure.com form.
    if host_matches "$_remote_host" ssh.dev.azure.com vs-ssh.visualstudio.com; then
        # v3/<org>/<project>/<repo>, matched case-sensitively: only the host
        # ignores case. The port is already off the host, so
        # ssh://git@ssh.dev.azure.com:22/v3/… reads the same.
        if [[ "$_remote_path" == v3/* ]]; then
            _ado_org="${_remote_path#v3/}"
            _ado_org="${_ado_org%%/*}"
        fi
    elif host_matches "$_remote_host" dev.azure.com; then
        _ado_org="${_remote_path%%/*}"
    elif host_matches "$_remote_host" '*.visualstudio.com'; then
        # Drops the last two labels whatever their case; a nested
        # a.b.visualstudio.com keeps a '.' and fails the check below.
        _ado_org="${_remote_host%.*.*}"
        _ado_legacy=true
    fi
    if [[ ! "$_ado_org" =~ ^[A-Za-z0-9_-]+$ ]]; then
        _ado_org=""
        return 1
    fi
}

# The ADO organization NAME, reconciled across every remote dialect, or failure.
ado_org_name() {
    local _ado_org _ado_legacy
    ado_parse_remote "$1" || return 1
    printf '%s' "$_ado_org"
}

# The organization URL `az --org` needs. Preserves each dialect's own form:
# a legacy <org>.visualstudio.com remote keeps that host.
ado_org_url() {
    local _ado_org _ado_legacy out
    ado_parse_remote "$1" || return 1
    if [[ "$_ado_legacy" == true ]]; then
        out="https://$_ado_org.visualstudio.com"
    else
        out="https://dev.azure.com/$_ado_org"
    fi
    # A second check, not the real gate: the org check in ado_parse_remote and
    # the two fixed forms above already guarantee this passes. It stays so a
    # future edit to either cannot hand az a URL outside Azure DevOps unnoticed.
    if ! ado_url_org "$out" >/dev/null; then
        echo "Error: internal check failed: the organization URL built from origin is not an Azure DevOps URL." >&2
        return 1
    fi
    printf '%s' "$out"
}

# The repository name from a remote (last path segment, minus .git), with
# percent-escapes decoded: a clone URL writes `My%20Repo` for the repository az
# calls "My Repo". Fails when there is no name.
origin_repo_name() {
    local path name
    path=$(url_after_host "$1") || return 1
    name="${path##*/}"
    # Decode %XX only; any other '%' or backslash is left as it is.
    name="${name//\\/\\\\}"
    while [[ "$name" =~ ^(.*)%([0-9A-Fa-f]{2})(.*)$ ]]; do
        name="${BASH_REMATCH[1]}\\x${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
    done
    printf -v name '%b' "$name"
    [[ -n "$name" ]] || return 1
    printf '%s' "$name"
}

# Path portion of a remote or URL, read by split_remote (so scp-style and URL
# remotes compare segment-wise), without a query string, fragment, trailing '/'
# or '.git'. Fails when split_remote finds no host. The path keeps any '@' in
# it: an earlier parser stripped `*@` from the whole string, and
# `.../tree/main/@types` came back as `types`.
url_after_host() {
    local _remote_host _remote_path path
    split_remote "$1"
    [[ -n "$_remote_host" ]] || return 1
    path="${_remote_path%%[?#]*}"
    path="${path%/}"
    printf '%s' "${path%.git}"
}

# owner/repo — GitHub numbers issues per REPOSITORY, so both segments matter.
#
# Each segment must be a plain GitHub name: letters, digits, '_', '.' and '-',
# and not '.' or '..'. The result goes to `gh --repo`, which reads a value with
# a ':' or '@' in it as a URL or another host:
# `https://github.com/git@127.0.0.1:o/r` once became `--repo git@127.0.0.1:o/r`,
# and gh sent its API call, with any GH_ENTERPRISE_TOKEN, to 127.0.0.1.
url_owner_repo() {
    local path parts IFS='/'
    path=$(url_after_host "$1") || return 1
    # Collapse repeated slashes: `github.com//owner/repo/...` otherwise yields an
    # empty first field and a legitimate same-repo reference is refused.
    while [[ "$path" == *//* ]]; do
        path="${path//\/\//\/}"
    done
    path="${path#/}"
    read -r -a parts <<< "$path"
    # Test the elements with :- defaults rather than ${#parts[@]}: on bash 3.2
    # (macOS) `read -a` can leave the array unset when the input is empty, and
    # ${#parts[@]} is then an unbound-variable error under `set -u`.
    if ! is_github_name "${parts[0]:-}" || ! is_github_name "${parts[1]:-}"; then
        return 1
    fi
    printf '%s/%s' "${parts[0]}" "${parts[1]}"
}

# A GitHub owner or repository name. The C locale keeps [A-Za-z] to ASCII.
is_github_name() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9_.-]+$ && "$1" != . && "$1" != .. ]]
}

# A canonical identity for "which repository/organization does this number
# belong to", comparable across dialects and casing.
#
#   $1  the URL (a git remote or a web URL)
#   $2  the host family, github|azdo|unknown, as host_kind reports it for the
#       repository being compared against. Both URLs are read the same way, so
#       an ADO repository compares organizations and a GitHub one owner/repo.
#
# ADO goes through ado_org_name rather than a raw host comparison. Comparing
# hosts rejected `git@ssh.dev.azure.com:v3/<org>/...` against the very
# work-item URL the ADO web UI produces for that same org — and a legacy
# <org>.visualstudio.com remote against a dev.azure.com URL, which are the same
# organization spelled two ways.
#
# The scope keeps its casing; the caller compares with equals_ignoring_case,
# because GitHub owners/repos and ADO orgs are case-insensitive while a clone
# URL carries whatever casing was typed. A user pasting the browser's
# canonical-cased URL is routine, not exotic.
reference_scope() {
    local url="$1" kind="${2:-unknown}" _remote_host _remote_path host owner_repo org
    if [[ "$kind" == "azdo" ]]; then
        # Assign first, then print: `printf "$(f)" || return 1` would bind the
        # || to printf, which succeeds on empty input, silently making an
        # underivable org compare equal to another underivable one.
        org=$(ado_org_name "$url") || return 1
        printf '%s' "$org"
        return 0
    fi
    split_remote "$url"
    host="$_remote_host"
    [[ -n "$host" ]] || return 1
    # Mirror host_kind, case and *.github.com included; an
    # exact-match guard here rejected www.github.com while detection accepted
    # it. Normalize to the bare host rather than stripping one label —
    # `${host#*.}` turned a.b.github.com into b.github.com, which still would
    # not match.
    if host_matches "$host" github.com '*.github.com'; then
        host="github.com"
    fi
    owner_repo=$(url_owner_repo "$url") || return 1
    printf '%s/%s' "$host" "$owner_repo"
}

# Do two URLs name the same repository/organization?
#
#   $1  the reference URL under test
#   $2  the URL to compare it against (in practice, origin)
#   $3  the host family of $2, as host_kind reports it
#
# Distinguishes WHOSE fault a "no" is, because the two are not the same claim
# and only one of them is about the user's input:
#   0  — yes, same scope
#   1  — the reference names somewhere else. The user's URL is foreign.
#   2  — the COMPARISON url could not be identified (absent, or unparsable).
#        Nothing can be said about the reference either way, and blaming it
#        would be a confident false statement — an earlier version reported a
#        perfectly ordinary same-repo URL as "pointed at another repository"
#        purely because the repo had no origin remote.
urls_same_scope() {
    local ref_url="$1" against_url="$2" kind="${3:-unknown}" ref_scope against_scope
    [[ -n "$against_url" ]] || return 2
    against_scope=$(reference_scope "$against_url" "$kind") || return 2
    [[ -n "$against_scope" ]] || return 2
    ref_scope=$(reference_scope "$ref_url" "$kind") || return 1
    [[ -n "$ref_scope" ]] || return 1
    equals_ignoring_case "$ref_scope" "$against_scope"
}
