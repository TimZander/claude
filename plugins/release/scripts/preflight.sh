#!/usr/bin/env bash
# Prod-config pre-flight for one release: what changed between the last release and the commit
# about to be released that production config has to keep up with (Handbook, Releasing
# Applications, Part A, Step 3). Read-only: it runs git show and git diff, nothing else.
#
#   bash preflight.sh <repo-dir> <from-ref> [<to-ref>] [--pipeline-file <path>]
#
#   <from-ref>  the last release tag (e.g. stc-release-2026.12.08)
#   <to-ref>    the commit to be released; default origin/main
#   --pipeline-file  the pipeline YAML, relative to the repo root; default azure-pipelines.yml
#
# It reports three sections, each "none" when it found nothing:
#   prod settings     names added, removed or changed under the pipeline's `prod:` → `settings:`,
#                     and any prod value that is empty, a <TODO>, or a $(variable) new since the tag
#   config keys       keys added to appsettings*.json, and configuration reads added to *.cs:
#                     each needs a prod value or a secret in the prod vault
#   (config keys and health checks skip test projects: any path segment containing "Test" or
#   "Tests" followed by "." or "/", e.g. App.Tests/ or App.IntegrationTests/)
#   health checks     health-check registrations added or removed in *.cs
#
# These are candidates for a person to check, not a verdict. Exit 0 when it ran (whatever it
# found), 2 on a usage error, 3 when a ref or the repository is not found.

set -euo pipefail

usage() {
    echo "usage: bash preflight.sh <repo-dir> <from-ref> [<to-ref>] [--pipeline-file <path>]" >&2
    exit 2
}

pipeline_file="azure-pipelines.yml"
positional=()
while [ $# -gt 0 ]; do
    case "$1" in
        --pipeline-file)
            [ $# -ge 2 ] || usage
            pipeline_file="$2"; shift 2 ;;
        -h|--help) usage ;;
        --*) echo "unknown option: $1" >&2; usage ;;
        *) positional+=("$1"); shift ;;
    esac
done
[ "${#positional[@]}" -ge 2 ] && [ "${#positional[@]}" -le 3 ] || usage

repo="${positional[0]}"
from="${positional[1]}"
to="${positional[2]:-origin/main}"

git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repository: $repo" >&2; exit 3; }
for ref in "$from" "$to"; do
    git -C "$repo" rev-parse --verify --quiet "$ref^{commit}" >/dev/null \
        || { echo "ref not found in $repo: $ref (fetch it first: git fetch origin --tags)" >&2; exit 3; }
done

# name<TAB>value for every `- name:` under `prod:` → `settings:` in the YAML on stdin.
prod_settings() {
    awk '
        function indent(s) { match(s, /^ */); return RLENGTH }
        function strip(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+#.*$/, "", s); sub(/[ \t]+$/, "", s);
                            gsub(/^["\x27]|["\x27]$/, "", s); return s }
        /^[ \t]*(#.*)?$/ { next }
        {
            ind = indent($0)
            if (inprod && ind <= prodind) { inprod = 0; insettings = 0 }
            # A YAML list may sit at the same indent as its key: "settings:", then "- name:" below it.
            if (insettings && (ind < setind || (ind == setind && $0 !~ /^ *- /))) { insettings = 0 }
        }
        /^ *prod:[ \t]*(#.*)?$/ { inprod = 1; prodind = ind; next }
        inprod && /^ *settings:[ \t]*(#.*)?$/ { insettings = 1; setind = ind; next }
        insettings && /^ *- name:/ {
            if (name != "") { print name "\t" value }
            line = $0; sub(/^ *- name:/, "", line); name = strip(line); value = ""; next
        }
        insettings && /^ *value:/ { line = $0; sub(/^ *value:/, "", line); value = strip(line); next }
        END { if (name != "") { print name "\t" value } }
    '
}

show_or_empty() {
    git -C "$repo" show "$1:$pipeline_file" 2>/dev/null || true
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

show_or_empty "$from" | prod_settings | sort > "$tmp/from"
show_or_empty "$to" | prod_settings | sort > "$tmp/to"

echo "Pre-flight $from..$to in $(basename "$(cd "$repo" && pwd)")"
echo

echo "== prod settings ($pipeline_file) =="
if ! git -C "$repo" cat-file -e "$to:$pipeline_file" 2>/dev/null; then
    echo "  $pipeline_file not found at $to: pass --pipeline-file"
else
    found=0
    cut -f1 "$tmp/from" | sort -u > "$tmp/from.names"
    cut -f1 "$tmp/to" | sort -u > "$tmp/to.names"
    while IFS= read -r n; do
        echo "  added:   $n = $(awk -F'\t' -v n="$n" '$1 == n { print $2; exit }' "$tmp/to")"; found=1
    done < <(comm -13 "$tmp/from.names" "$tmp/to.names")
    while IFS= read -r n; do
        echo "  removed: $n  (a deploy never deletes an App Service setting: delete it from app-<app>-p-26 by hand)"; found=1
    done < <(comm -23 "$tmp/from.names" "$tmp/to.names")
    while IFS=$'\t' read -r n v; do
        old="$(awk -F'\t' -v n="$n" '$1 == n { print $2; exit }' "$tmp/from")"
        echo "  changed: $n: $old -> $v"; found=1
    done < <(comm -13 "$tmp/from" "$tmp/to" | awk -F'\t' 'NR == FNR { seen[$1] = 1; next } ($1 in seen)' "$tmp/from.names" -)
    while IFS=$'\t' read -r n v; do
        if [ -z "$v" ] || printf '%s' "$v" | grep -qi '<todo>'; then
            echo "  BAD:     $n has no usable prod value ('$v'): the template writes nothing and fails the deploy"; found=1
        fi
    done < "$tmp/to"
    while IFS=$'\t' read -r n v; do
        case "$v" in
            *'$('*) grep -qF "$v" "$tmp/from" 2>/dev/null \
                || { echo "  variable: $n = $v is new: check the pipeline defines it"; found=1; } ;;
        esac
    done < "$tmp/to"
    [ "$found" = 1 ] || echo "  none"
fi
echo

echo "== config keys (each needs a prod value or a secret in kv-<app>-p-26) =="
found=0
while IFS= read -r line; do
    echo "  $line"; found=1
done < <(
    git -C "$repo" diff --unified=0 "$from" "$to" -- '*appsettings*.json' \
        | awk '/^\+\+\+ b\// { f = substr($0, 7); next }
               f ~ /(^|\/)[^\/]*Tests?[.\/]/ { next }
               /^\+[^+]/ && /"[^"]+"[ \t]*:/ { l = substr($0, 2); sub(/^[ \t]+/, "", l); print f ": " l }'
    git -C "$repo" diff --unified=0 "$from" "$to" -- '*.cs' \
        | awk '/^\+\+\+ b\// { f = substr($0, 7); next }
               f ~ /(^|\/)[^\/]*Tests?[.\/]/ { next }
               /^\+[^+]/ && /(Configuration\[|GetSection\(|GetRequiredSection\(|GetValue<|GetConnectionString\(|BindConfiguration\(|ConfigurationKeyName)/ {
                   l = substr($0, 2); sub(/^[ \t]+/, "", l); print f ": " l }'
)
[ "$found" = 1 ] || echo "  none"
echo

echo "== health checks (a new one has to pass in production, or the deploy fails) =="
found=0
while IFS= read -r line; do
    echo "  $line"; found=1
done < <(
    git -C "$repo" diff --unified=0 "$from" "$to" -- '*.cs' \
        | awk '/^\+\+\+ b\// { f = substr($0, 7); next }
               f ~ /(^|\/)[^\/]*Tests?[.\/]/ { next }
               /^[+-][^+-]/ && /(\.AddCheck[<(]|AddTypeActivatedCheck|AddDbContextCheck|AddUrlGroup|AddSqlServer\(|: *IHealthCheck)/ {
                   sign = (substr($0, 1, 1) == "+") ? "added:  " : "removed:"
                   l = substr($0, 2); sub(/^[ \t]+/, "", l); print sign " " f ": " l }'
)
[ "$found" = 1 ] || echo "  none"
