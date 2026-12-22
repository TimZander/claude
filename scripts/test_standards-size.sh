#!/usr/bin/env bash
# Fails when the team standards file grows past its size limit. It loads in every session of every
# developer, so a new rule has to be short, or replace one, or live in a skill, hook or linter.
#
# Usage: test_standards-size.sh [<file>]   (default: standards/CLAUDE.md)
set -u

readonly LIMIT_BYTES=6144
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
file="${1:-$repo_root/standards/CLAUDE.md}"

if [ ! -s "$file" ]; then
    echo "FAIL $file is missing or empty" >&2
    exit 1
fi

# Without CRs, so a Windows checkout measures the same as CI.
size="$(tr -d '\r' < "$file" | wc -c | tr -d ' ')"
if [ "$size" -gt "$LIMIT_BYTES" ]; then
    echo "FAIL $file is $size bytes; the limit is $LIMIT_BYTES." >&2
    echo "Shorten or move a rule instead of raising the limit: see 'Shared Team Standards' in CLAUDE.md." >&2
    exit 1
fi
echo "PASS $file is $size bytes (limit $LIMIT_BYTES)"
