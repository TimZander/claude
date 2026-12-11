#!/usr/bin/env bash
# Prod-config pre-flight for one release: what changed between the last release and the commit
# about to be released that production config has to keep up with (Handbook, Releasing
# Applications, "Pre-flight the production-only config"). Read-only: it runs git show, git diff
# and git merge-base, nothing else.
#
#   bash preflight.sh <repo-dir> <from-ref> [<to-ref>] [--pipeline-file <path>]
#
#   <from-ref>  the commit prod has: the last release tag, or for an app with no tags the commit
#               ReleaseNotesGenerator reports as prod's
#   <to-ref>    the commit to be released; default origin/main
#   --pipeline-file  the pipeline YAML, relative to the repo root; default azure-pipelines.yml
#
# The diff is between the two trees, so every merge in the range counts, however many there are,
# and a change made and undone inside the range does not. Sections, each "none" when empty:
#
#   prod settings     names added, removed or changed under the pipeline's `prod:` → `settings:`;
#                     any prod value that is empty or a <TODO>; any $(variable) new since <from>;
#                     any entry the parser cannot read (flow style, block scalars), as UNREAD
#   other prod parameters
#                     lines added or removed in the rest of the `prod:` block (keyVaultUri,
#                     smoke, e22Api, securePay, customDomain ...)
#   config keys       keys added to appsettings*.json (the key only, never the value), and
#                     configuration reads added to *.cs
#   health checks     health-check registrations added or removed in *.cs; a line removed and
#                     added unchanged in the same file (moved) is not reported
#
# When the pipeline has no `prod:` → `settings:` block at <to-ref> (an app that is not on the App
# Service template), the first two sections say so instead of "none": nothing was checked there.
# Test projects are skipped: a path with a directory named like *Test, *Tests, *Test.* or
# *Tests.* (any case), e.g. App.Tests/ or App.IntegrationTests/; a file like SpeedTest.cs is not.
#
# These are candidates for a person to check, not a verdict. Exit 0 when it ran (whatever it
# found), 2 on a usage error, 3 when a ref or the repository is not found.

set -euo pipefail
export LC_ALL=C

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

# The parsers below read `git diff` output, so pin the options a user's git config could change.
gitdiff() {
    git -C "$repo" -c diff.noprefix=false -c diff.mnemonicPrefix=false -c core.quotePath=false \
        diff --no-color --no-ext-diff --unified=0 "$from" "$to" -- "$@"
}

# Prod block of the YAML on stdin, one record per line:
#   S<TAB>name<TAB>value   a `- name:` / `value:` entry under prod → settings
#   U<TAB>text             an entry under prod → settings this parser cannot read
#   P<TAB>text             any other non-comment line of the prod block, trimmed
# Prints nothing when there is no prod block.
prod_block() {
    awk '
        function indent(s) { match(s, /^ */); return RLENGTH }
        function scalar(s,   q, rest) {
            sub(/^[ \t]+/, "", s)
            q = substr(s, 1, 1)
            if (q == "\"" || q == "\x27") {
                rest = substr(s, 2)
                if (index(rest, q) > 0) { return substr(rest, 1, index(rest, q) - 1) }
                return rest
            }
            sub(/[ \t]+#.*$/, "", s); sub(/[ \t]+$/, "", s); return s
        }
        function flush() { if (name != "") { print "S\t" name "\t" value }; name = ""; value = "" }
        { sub(/\r$/, "") }
        /^[ \t]*(#.*)?$/ { next }
        {
            ind = indent($0)
            if (inprod && ind <= prodind) { flush(); inprod = 0; insettings = 0 }
            # A YAML list may sit at the same indent as its key: "settings:", then "- name:" below it.
            if (insettings && (ind < setind || (ind == setind && $0 !~ /^ *- /))) { flush(); insettings = 0 }
        }
        /^ *["\x27]?prod["\x27]?:[ \t]*(#.*)?$/ { inprod = 1; prodind = ind; next }
        inprod && /^ *settings:[ \t]*(#.*)?$/ { insettings = 1; setind = ind; next }
        insettings && /^ *- *name:/ { flush(); line = $0; sub(/^ *- *name:/, "", line); name = scalar(line); next }
        insettings && /^ *value:[ \t]*[>|]/ { line = $0; sub(/^ */, "", line); print "U\t" name ": " line; value = "(block scalar, not read)"; next }
        insettings && /^ *value:/ { line = $0; sub(/^ *value:/, "", line); value = scalar(line); next }
        insettings {
            # Anything else in the list: flow style, value-first entries, block-scalar bodies.
            if (value == "(block scalar, not read)" && $0 !~ /^ *- /) { next }
            line = $0; sub(/^ */, "", line); print "U\t" line; next
        }
        inprod { line = $0; sub(/^ */, "", line); sub(/[ \t]+#.*$/, "", line); print "P\t" line }
        END { flush() }
    '
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

pipeline_at() { git -C "$repo" show "$1:$pipeline_file" 2>/dev/null || true; }

pipeline_at "$from" | prod_block > "$tmp/from.all"
pipeline_at "$to" | prod_block > "$tmp/to.all"
for side in from to; do
    awk -F'\t' '$1 == "S" { print $2 "\t" $3 }' "$tmp/$side.all" | sort > "$tmp/$side"
    awk -F'\t' '$1 == "P" { print $2 }' "$tmp/$side.all" | sort > "$tmp/$side.params"
    cut -f1 "$tmp/$side" | sort -u > "$tmp/$side.names"
done

value_of() { awk -F'\t' -v n="$1" '$1 == n { print $2; exit }' "$2"; }

echo "Pre-flight $from..$to in $(basename "$(cd "$repo" && pwd -P)")"
if ! git -C "$repo" merge-base --is-ancestor "$from" "$to"; then
    echo "WARNING: $from is not an ancestor of $to, so this compares unrelated trees: check the range"
fi
echo

echo "== prod settings ($pipeline_file) =="
if ! git -C "$repo" cat-file -e "$to:$pipeline_file" 2>/dev/null; then
    echo "  $pipeline_file not found at $to: nothing checked (pass --pipeline-file)"
elif [ ! -s "$tmp/to.all" ]; then
    echo "  no prod: block in $pipeline_file: nothing checked (an app off the App Service template keeps prod config elsewhere)"
else
    found=0
    while IFS= read -r n; do
        echo "  added:    $n = $(value_of "$n" "$tmp/to")"; found=1
    done < <(comm -13 "$tmp/from.names" "$tmp/to.names")
    while IFS= read -r n; do
        echo "  removed:  $n (a deploy never deletes an App Service setting: delete it from the prod app by hand)"; found=1
    done < <(comm -23 "$tmp/from.names" "$tmp/to.names")
    while IFS= read -r n; do
        old="$(value_of "$n" "$tmp/from")"; new="$(value_of "$n" "$tmp/to")"
        [ "$old" = "$new" ] || { echo "  changed:  $n: $old -> $new"; found=1; }
    done < <(comm -12 "$tmp/from.names" "$tmp/to.names")
    while IFS=$'\t' read -r n v; do
        if [ -z "$v" ] || printf '%s' "$v" | grep -qi -- '<todo>'; then
            echo "  BAD:      $n has no usable prod value ('$v'): the build fails and the template writes nothing"; found=1
        fi
    done < "$tmp/to"
    while IFS=$'\t' read -r n v; do
        case "$v" in
            *'$('*) grep -qF -- "$v" "$tmp/from" \
                || { echo "  variable: $n = $v is new: check the pipeline defines it"; found=1; } ;;
        esac
    done < "$tmp/to"
    while IFS=$'\t' read -r _ text; do
        echo "  UNREAD:   $text (not parsed: check this entry by hand)"; found=1
    done < <(awk -F'\t' '$1 == "U"' "$tmp/to.all")
    [ "$found" = 1 ] || echo "  none"
fi
echo

echo "== other prod parameters ($pipeline_file) =="
if [ -s "$tmp/to.all" ]; then
    found=0
    while IFS= read -r l; do echo "  added:    $l"; found=1; done < <(comm -13 "$tmp/from.params" "$tmp/to.params")
    while IFS= read -r l; do echo "  removed:  $l"; found=1; done < <(comm -23 "$tmp/from.params" "$tmp/to.params")
    [ "$found" = 1 ] || echo "  none"
else
    echo "  nothing checked (see above)"
fi
echo

# File-tracking prologue shared by the diff parsers: f is the file a hunk line belongs to, taken
# from "+++ b/" or, for a deleted file, from "--- a/". Test projects set f to "".
FILES='
    { sub(/\r$/, "") }
    /^--- a\// { minus = substr($0, 7); next }
    /^--- \/dev\/null/ { minus = ""; next }
    /^\+\+\+ b\// { f = substr($0, 7); if (f ~ /(^|\/)[^\/]*[Tt][Ee][Ss][Tt][Ss]?(\.[^\/]*)?\//) { f = "" }; next }
    /^\+\+\+ \/dev\/null/ { f = minus; if (f ~ /(^|\/)[^\/]*[Tt][Ee][Ss][Tt][Ss]?(\.[^\/]*)?\//) { f = "" }; next }
    /^diff --git / { f = "" ; next }
    f == "" { next }
'

echo "== config keys (each needs a prod value or a secret in the prod vault) =="
found=0
while IFS= read -r line; do
    echo "  $line"; found=1
done < <(
    # Keys only, never values; a key removed and added again in the same file (a rewritten line)
    # is not new.
    gitdiff '*appsettings*.json' | awk "$FILES"'
        /^[+-][^+-]/ && match($0, /"[^"]+"[ \t]*:/) {
            k = substr($0, RSTART, RLENGTH); sub(/[ \t]*:$/, "", k); key = f SUBSEP k
            if (substr($0, 1, 1) == "+") { add[key]++ } else { del[key]++ }
            if (!(key in order)) { order[key] = ++n; keys[n] = key }
        }
        END {
            for (i = 1; i <= n; i++) {
                key = keys[i]; split(key, part, SUBSEP)
                if (add[key] > del[key]) { print part[1] ": " part[2] }
            }
        }'
    gitdiff '*.cs' | awk "$FILES"'
        /^\+[^+]/ && /([cC]onfiguration\[|GetSection\(|GetRequiredSection\(|GetValue<|GetConnectionString\(|BindConfiguration\(|ConfigurationKeyName|Configure<|GetEnvironmentVariable\()/ {
            l = substr($0, 2); sub(/^[ \t]+/, "", l); print f ": " l }'
)
[ "$found" = 1 ] || echo "  none"
echo

echo "== health checks (a new one has to pass in production, or the deploy fails) =="
found=0
while IFS= read -r line; do
    echo "  $line"; found=1
done < <(
    gitdiff '*.cs' | awk "$FILES"'
        /^[+-][^+-]/ && /(\.AddCheck[<(]|AddTypeActivatedCheck|AddDbContextCheck|AddUrlGroup|AddSqlServer\(|AddAzureCosmosDB|AddRedis|class .*[:,][ \t]*IHealthCheck)/ {
            l = substr($0, 2); sub(/^[ \t]+/, "", l); sub(/[ \t]+$/, "", l)
            key = f SUBSEP l
            if (substr($0, 1, 1) == "+") { add[key]++ } else { del[key]++ }
            if (!(key in order)) { order[key] = ++n; keys[n] = key }
        }
        END {
            for (i = 1; i <= n; i++) {
                key = keys[i]; split(key, part, SUBSEP)
                for (j = del[key] - add[key]; j > 0; j--) { print "removed:  " part[1] ": " part[2] }
                for (j = add[key] - del[key]; j > 0; j--) { print "added:    " part[1] ": " part[2] }
            }
        }'
)
[ "$found" = 1 ] || echo "  none"
