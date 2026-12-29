#!/usr/bin/env bash
#
# Merges the team settings into the developer's settings.json, then removes
# the allow and ask entries the team has withdrawn. Called by setup-env.sh; the
# PowerShell twin is scripts/Sync-TeamSettings.ps1, and the two must behave
# the same.
#
# Usage: sync-settings.sh <team settings.json> <withdrawn-allow.json> <target settings.json>
#
# - No target yet: the team file is copied in as the target.
# - Otherwise scripts/merge_settings.py merges (team = base, the developer's
#   values win, arrays are unioned) and drops the withdrawn entries.
# - A withdrawn list that is missing or malformed never blocks the merge: the
#   team ask rules are still written, nothing is removed, and the exit code is 1.
# - Before an update the previous file is copied to <target>.team-sync.bak and
#   the target is rewritten in place, so a symlinked target keeps its link.
# - Removals are reported only after the write succeeds.
#
# Exit codes: 0 written or already current; 1 incomplete (see stderr): no
# Python, merge failed (target untouched), or withdrawn list unreadable (merged,
# nothing removed); 2 usage error.

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "usage: sync-settings.sh <team settings.json> <withdrawn-allow.json> <target settings.json>" >&2
    exit 2
fi

SETTINGS_SOURCE="$1"
WITHDRAWN_SOURCE="$2"
SETTINGS_TARGET="$3"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ ! -f "$SETTINGS_SOURCE" ]; then
    echo "No team settings file at $SETTINGS_SOURCE - skipping settings sync."
    exit 0
fi

if [ ! -f "$SETTINGS_TARGET" ]; then
    cp "$SETTINGS_SOURCE" "$SETTINGS_TARGET"
    echo "Created $SETTINGS_TARGET with team settings."
    exit 0
fi

# Python replaces jq here: jq is often absent on Windows/Git-Bash, where it used
# to silently skip the whole settings sync.
PYTHON_BIN=""
for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then
        PYTHON_BIN="$candidate"
        break
    fi
done
if [ -z "$PYTHON_BIN" ]; then
    echo "Error: neither python3 nor python found - cannot merge settings.json." >&2
    echo "       Install Python (or merge $SETTINGS_TARGET manually) and re-run." >&2
    exit 1
fi

# The helper's stderr (removals, warnings) is held back so removals are
# reported only once the file is written.
MESSAGES="$(mktemp)"
trap 'rm -f "$MESSAGES"' EXIT
STATUS=0
MERGED="$("$PYTHON_BIN" "$SCRIPT_DIR/merge_settings.py" "$SETTINGS_SOURCE" "$SETTINGS_TARGET" "$WITHDRAWN_SOURCE" 2>"$MESSAGES")" || STATUS=$?

if { [ "$STATUS" -ne 0 ] && [ "$STATUS" -ne 3 ]; } || [ -z "$MERGED" ]; then
    cat "$MESSAGES" >&2
    echo "Error: settings merge failed - leaving $SETTINGS_TARGET unchanged." >&2
    exit 1
fi

if [ "$MERGED" = "$(cat "$SETTINGS_TARGET")" ]; then
    echo "Settings in $SETTINGS_TARGET are already up to date."
else
    cp "$SETTINGS_TARGET" "$SETTINGS_TARGET.team-sync.bak"
    printf '%s\n' "$MERGED" > "$SETTINGS_TARGET"
    echo "Merged team settings into $SETTINGS_TARGET (previous version: $SETTINGS_TARGET.team-sync.bak)."
fi
cat "$MESSAGES" >&2

if [ "$STATUS" -eq 3 ]; then
    exit 1
fi
exit 0
