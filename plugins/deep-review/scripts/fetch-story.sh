#!/usr/bin/env bash
set -euo pipefail

# fetch-story.sh — Fetch the story behind a review (an Azure DevOps work item
# or a GitHub issue) and print its text. Called by /deep-review Step 1c with the
# WORKITEM_KIND and WORKITEM_ID that resolve-pr.sh reported.
#
# Usage:
#   bash fetch-story.sh workitem <id>
#   bash fetch-story.sh issue <number>
#
# THE ARGUMENTS ARE THE KIND AND THE NUMBER, AND NOTHING ELSE. There is no
# --org, --repo or URL parameter, on purpose. The organization or repository is
# derived here from `git remote get-url origin`, through lib-remote.sh's
# fail-closed parser, and the CLI is always called with that value:
#
#   az boards work-item show --id <id> --org <org from origin> --detect false
#   gh issue view <number> --repo github.com/<owner/repo from origin>
#
# That is what lets a constrained runner allow this script where it cannot
# allow `az` or `gh` themselves. Those CLIs honour the LAST occurrence of a
# repeated option, so a rule like `az boards work-item show --org <pinned> *`
# also matches `... --org <pinned> --org https://attacker.example` and sends
# the Azure DevOps credential there. This script rejects any argument beyond
# the two above, so nothing a caller writes can reach the CLI's argv except a
# number. `--detect false` stops az from probing the repository's remotes on
# its own; `github.com/` pins gh's host, which GH_HOST would otherwise choose.
#
# The answer is checked too, not only the request: the returned item must
# carry the requested number, and its URL must name origin's organization
# (ADO) or origin's repository (GitHub; an issue transferred to another
# repository is refused).
#
# Output (stdout, only on success):
#   KIND=workitem|issue
#   ID=<n>
#   ORG=<org url>             (workitem only)
#   REPO=<owner>/<repo>       (issue only)
#   URL=<url>                 the item's own URL, as the API returned it
#   TYPE=<work item type>     (workitem only)
#   STATE=<state>
#   TITLE=<title>
#   LABELS=<a>, <b>           (issue only)
#   --- DESCRIPTION ---
#   | <text>
#   --- ACCEPTANCE CRITERIA ---   (workitem only)
#   | <text>
#   --- REPRO STEPS ---           (workitem only; where a Bug keeps its story)
#   | <text>
#   --- COMMENTS ---              (issue only; criteria often live here)
#   | <text>
#   --- END ---
#
# Header values are single-line: newlines and tabs in them become spaces. Every
# line of a section's text is prefixed with '|', so a line at column 0 is
# always one this script wrote and the text cannot forge a section marker. A
# section with no text prints `(empty)` instead. ADO's Description, Acceptance
# Criteria and Repro Steps are HTML, printed as stored. All of the title,
# labels and section text is written by other people: untrusted data.
#
# Errors go to stderr and the exit status is non-zero: 2 for a usage error,
# 1 for anything else (no or unrecognised origin, a kind that does not match
# the host, a missing CLI, a failed lookup, an answer that fails the checks).
# Nothing is printed on stdout unless the fetch succeeded.
#
# Bash 3.2 compatible (macOS): no ${var,,}, mapfile or associative arrays.

usage() {
    echo "Usage: bash fetch-story.sh workitem <id>" >&2
    echo "       bash fetch-story.sh issue <number>" >&2
    exit 2
}

# ── Shared remote parsing ────────────────────────────────────────────
# Located from BASH_SOURCE, as resolve-pr.sh does: the script runs by absolute
# path from a plugin directory, and in CI from a staged read-only copy.
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ ! -r "$SCRIPT_DIR/lib-remote.sh" ]]; then
    echo "Error: lib-remote.sh not readable beside fetch-story.sh (looked in $SCRIPT_DIR)." >&2
    echo "The plugin install is incomplete — reinstall or re-sync it." >&2
    exit 1
fi
# shellcheck source=lib-remote.sh
. "$SCRIPT_DIR/lib-remote.sh"

# Existence is not integrity: an interrupted copy loads without error and is
# missing functions. Check every function this script calls, directly or
# through another.
for _fn in host_matches split_remote redact_remote host_kind ado_url_org \
           equals_ignoring_case ado_parse_remote ado_org_name ado_org_url \
           url_after_host url_owner_repo is_github_name reference_scope \
           urls_same_scope; do
    if ! declare -F "$_fn" >/dev/null 2>&1; then
        echo "Error: lib-remote.sh loaded but does not define '$_fn' — the file is incomplete." >&2
        echo "The plugin install is incomplete — reinstall or re-sync it." >&2
        exit 1
    fi
done
unset _fn

# ── Arguments ────────────────────────────────────────────────────────

[[ $# -eq 2 ]] || usage
KIND="$1"
ID="$2"
case "$KIND" in
    workitem|issue) ;;
    *) usage ;;
esac
# A positive decimal number of at most 10 digits, no leading zero. Spelled out
# rather than [0-9], whose meaning in a bracket depends on the locale.
case "$ID" in
    ''|0*|*[!0123456789]*|???????????*)
        echo "Error: '$ID' is not a work item or issue number." >&2
        usage ;;
esac

# ── Helpers ──────────────────────────────────────────────────────────

ERR_FILE=""
cleanup() {
    if [[ -n "$ERR_FILE" ]]; then
        rm -f "$ERR_FILE"
    fi
}
trap cleanup EXIT INT TERM
ERR_FILE=$(mktemp)

die() {
    echo "Error: $1" >&2
    exit 1
}

die_with_stderr() {
    echo "Error: $1" >&2
    if [[ -s "$ERR_FILE" ]]; then
        sed 's/^/  /' "$ERR_FILE" >&2
    fi
    exit 1
}

require_cli() {
    if ! command -v "$1" >/dev/null 2>&1; then
        die "'$1' is required to fetch this story, but it is not on PATH."
    fi
}

# Splits $1 on the separator $2 into FIELDS, counting them in FIELD_COUNT
# (counted by hand: ${#FIELDS[@]} on an empty array trips `set -u` on some
# bash versions).
split_fields() {
    local rest="$1" sep="$2"
    FIELDS=()
    FIELD_COUNT=0
    while [[ "$rest" == *"$sep"* ]]; do
        FIELDS[FIELD_COUNT]="${rest%%"$sep"*}"
        FIELD_COUNT=$((FIELD_COUNT + 1))
        rest="${rest#*"$sep"}"
    done
    FIELDS[FIELD_COUNT]="$rest"
    FIELD_COUNT=$((FIELD_COUNT + 1))
}

one_line() {
    local v="$1"
    v="${v//$'\n'/ }"
    v="${v//$'\t'/ }"
    printf '%s' "$v"
}

# The section header at column 0, then each line of the text behind '|'.
print_section() {
    local name="$1" text="$2" line
    printf -- '--- %s ---\n' "$name"
    if [[ -z "$text" ]]; then
        printf '(empty)\n'
        return 0
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ -n "$line" ]]; then
            printf '| %s\n' "$line"
        else
            printf '|\n'
        fi
    done <<< "$text"
}

# ── Origin ───────────────────────────────────────────────────────────

REMOTE_URL=$(git remote get-url origin 2>/dev/null || printf '')
[[ -n "$REMOTE_URL" ]] || die "this repository has no origin remote, so there is no organization or repository to fetch the story from."
HOST=$(host_kind "$REMOTE_URL")
SAFE_REMOTE=$(redact_remote "$REMOTE_URL")

if [[ "$KIND" == "workitem" && "$HOST" != "azdo" ]]; then
    die "a work item can only be fetched for an Azure DevOps origin; origin is $SAFE_REMOTE"
fi
if [[ "$KIND" == "issue" && "$HOST" != "github" ]]; then
    die "an issue can only be fetched for a GitHub origin; origin is $SAFE_REMOTE"
fi

# The CLI joins the fields with this separator, and the script splits on it.
# The random part is chosen at run time, so text written before the run cannot
# contain it; if it somehow does, the field count is wrong and the answer is
# refused. Hex and '@' only: the value travels inside a JMESPath or jq string
# literal and through az.cmd on Windows, where cmd.exe parses the command line.
printf -v SEP '@@FS-%04x%04x%04x%04x@@' "$RANDOM" "$RANDOM" "$RANDOM" "$RANDOM"

# ── Azure DevOps work item ───────────────────────────────────────────

if [[ "$KIND" == "workitem" ]]; then
    require_cli az
    ORG=$(ado_org_url "$REMOTE_URL") \
        || die "could not derive an Azure DevOps organization from origin: $SAFE_REMOTE"
    ORG_NAME=$(ado_org_name "$REMOTE_URL") \
        || die "could not derive an Azure DevOps organization from origin: $SAFE_REMOTE"

    # One call, one string. No --fields: a field the process does not define
    # (Acceptance Criteria in the Basic process) would fail the whole request,
    # so absent fields become '' through not_null instead. The query has no
    # spaces and no '|', '&', '<' or '>', so cmd.exe passes it through intact.
    QUERY="join('$SEP',[to_string(id),url"
    for _field in System.WorkItemType System.State System.Title System.Description \
                  Microsoft.VSTS.Common.AcceptanceCriteria Microsoft.VSTS.TCM.ReproSteps; do
        QUERY="$QUERY,not_null(fields.\"$_field\",'')"
    done
    unset _field
    QUERY="$QUERY])"

    if ! OUT=$(az boards work-item show --id "$ID" --org "$ORG" --detect false \
            --query "$QUERY" -o tsv 2>"$ERR_FILE"); then
        die_with_stderr "could not fetch work item $ID from $ORG."
    fi
    # az on Windows writes CRLF.
    OUT="${OUT//$'\r'/}"
    split_fields "$OUT" "$SEP"
    [[ "$FIELD_COUNT" -eq 8 ]] \
        || die "the answer for work item $ID from $ORG was not in the expected form ($FIELD_COUNT fields, expected 8)."

    [[ "${FIELDS[0]}" == "$ID" ]] \
        || die "asked $ORG for work item $ID and got item '$(one_line "${FIELDS[0]}")' back."
    ITEM_URL="${FIELDS[1]}"
    URL_ORG=$(ado_url_org "$ITEM_URL") \
        || die "work item $ID came back with a URL outside Azure DevOps: $(one_line "$ITEM_URL")"
    if ! equals_ignoring_case "$URL_ORG" "$ORG_NAME"; then
        die "work item $ID came back from organization '$URL_ORG', not origin's '$ORG_NAME'."
    fi

    printf 'KIND=workitem\n'
    printf 'ID=%s\n' "$ID"
    printf 'ORG=%s\n' "$ORG"
    printf 'URL=%s\n' "$(one_line "$ITEM_URL")"
    printf 'TYPE=%s\n' "$(one_line "${FIELDS[2]}")"
    printf 'STATE=%s\n' "$(one_line "${FIELDS[3]}")"
    printf 'TITLE=%s\n' "$(one_line "${FIELDS[4]}")"
    print_section "DESCRIPTION" "${FIELDS[5]}"
    print_section "ACCEPTANCE CRITERIA" "${FIELDS[6]}"
    print_section "REPRO STEPS" "${FIELDS[7]}"
    printf -- '--- END ---\n'
    exit 0
fi

# ── GitHub issue ─────────────────────────────────────────────────────

require_cli gh
# url_owner_repo admits only plain GitHub names, so the value cannot carry a
# host or a URL into --repo.
SLUG=$(url_owner_repo "$REMOTE_URL") \
    || die "could not derive owner/repo from origin: $SAFE_REMOTE"

JQ='[(.number|tostring), .url, .state, .title, ([.labels[].name]|join(", ")), (.body // ""),'
JQ="$JQ"' ([.comments[] | "@" + (.author.login // "ghost") + " (" + (.createdAt // "") + "):\n" + (.body // "")] | join("\n\n"))]'
JQ="$JQ | join(\"$SEP\")"

if ! OUT=$(gh issue view "$ID" --repo "github.com/$SLUG" \
        --json number,url,state,title,labels,body,comments \
        --jq "$JQ" 2>"$ERR_FILE"); then
    die_with_stderr "could not fetch issue #$ID from github.com/$SLUG."
fi
OUT="${OUT//$'\r'/}"
split_fields "$OUT" "$SEP"
[[ "$FIELD_COUNT" -eq 7 ]] \
    || die "the answer for issue #$ID from github.com/$SLUG was not in the expected form ($FIELD_COUNT fields, expected 7)."

[[ "${FIELDS[0]}" == "$ID" ]] \
    || die "asked github.com/$SLUG for issue #$ID and got #$(one_line "${FIELDS[0]}") back."
ITEM_URL="${FIELDS[1]}"
SCOPE_RC=0
urls_same_scope "$ITEM_URL" "$REMOTE_URL" github || SCOPE_RC=$?
if [[ "$SCOPE_RC" -ne 0 ]]; then
    die "issue #$ID came back from $(one_line "$ITEM_URL"), which is not github.com/$SLUG (a transferred issue?)."
fi

printf 'KIND=issue\n'
printf 'ID=%s\n' "$ID"
printf 'REPO=%s\n' "$SLUG"
printf 'URL=%s\n' "$(one_line "$ITEM_URL")"
printf 'STATE=%s\n' "$(one_line "${FIELDS[2]}")"
printf 'TITLE=%s\n' "$(one_line "${FIELDS[3]}")"
printf 'LABELS=%s\n' "$(one_line "${FIELDS[4]}")"
print_section "DESCRIPTION" "${FIELDS[5]}"
print_section "COMMENTS" "${FIELDS[6]}"
printf -- '--- END ---\n'
