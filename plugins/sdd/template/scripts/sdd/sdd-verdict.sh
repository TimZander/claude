#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init), on GitHub only. Re-running sdd-init overwrites this
# file.
#
# Reads a verdict from a GitHub Actions log, for /sdd:archive-pr on GitHub.
#
#   bash sdd-verdict.sh [--line <name>] <log-file>
#       Reads a CI log and prints `verdict=<state>` and `base=<sha>`. Counts only
#       whole lines (after GitHub's timestamp prefix, or `gh run view --log`'s
#       job, step and timestamp), takes the last, and accepts `success` only
#       when the line right before it is the `- compared base` line. Accepts
#       the `openspec/archive-mechanical:` spelling too.
#       With --line, reads another check's verdict instead: the last whole line
#       `<name>: success|failure|error`, with `base=unknown`. For the extra
#       verdicts a repository names in package.json ("archiveVerdicts").
#
# Exit status: 0 a verdict read, 1 no trustworthy verdict (`verdict=none`), 2 usage error,
# 3 internal error.

set -euo pipefail

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

internal() {
    echo "sdd-verdict: $*" >&2
    exit 3
}

cmd_verdict() {
    local line=""
    if [ "${1:-}" = "--line" ]; then
        [ $# -ge 2 ] || usage
        line="$2"
        shift 2
        [[ "$line" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || usage
    fi
    [ $# -eq 1 ] || usage
    [ -f "$1" ] || internal "no such log file: $1"
    if [ -n "$line" ]; then
        # Another check's verdict: the last whole line `<name>: <state>`, nothing more.
        awk -v name="$line" '
            BEGIN {
                ts = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z "
                ghts = "^[^\t]+\t[^\t]*\t[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z "
            }
            {
                sub(/\r$/, "")
                # A raw log line is `<timestamp> <text>`; a `gh run view --log` line is
                # `<job>\t<step>\t<timestamp> <text>`. Strip only those, so a tab in the
                # text never makes what follows it count.
                if ($0 ~ ts) { sub(ts, "") }
                else if ($0 ~ ghts) { sub(/^[^\t]+\t[^\t]*\t/, ""); sub(ts, "") }
                n = length(name) + 2
                if (substr($0, 1, n) == name ": ") {
                    v = substr($0, n + 1)
                    if (v == "success" || v == "failure" || v == "error") { verdict = v }
                }
            }
            END {
                if (verdict == "") { print "verdict=none"; exit 1 }
                print "verdict=" verdict
                print "base=unknown"
            }
        ' "$1"
        return
    fi
    # Strip a log line to the text the step printed: drop `gh run view --log`'s
    # `<job>\t<step>\t` and GitHub's `<timestamp> ` prefix, nothing else. A line
    # with any other prefix (such as the `  | ` on quoted output) never matches.
    awk '
        BEGIN { ts = "^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+Z " }
        {
            sub(/\r$/, "")
            if ($0 ~ /^checks\t[^\t]*\t/) { sub(/^checks\t[^\t]*\t/, "") }
            if ($0 ~ ts) { sub(ts, "") }
            if ($0 ~ /^(openspec\/)?archive-mechanical: (success|failure|not-an-archive-pr)$/) {
                v = $0; sub(/^.*: /, "", v)
                b = ""
                if (prev ~ /^- compared base [0-9a-f]+ with result [0-9a-f]+$/) {
                    b = prev; sub(/^- compared base /, "", b); sub(/ .*$/, "", b)
                }
                verdict = v; base = b
            }
            prev = $0
        }
        END {
            if (verdict == "") { print "verdict=none"; exit 1 }
            if (verdict == "success" && base == "") { print "verdict=none"; exit 1 }
            print "verdict=" verdict
            print "base=" (base == "" ? "unknown" : base)
        }
    ' "$1"
}

cmd_verdict "$@"
