#!/usr/bin/env bash
# Regression guard for issue #157 — the `git config` GET footgun.
#
# Bug: placing a read flag AFTER the key (`git config user.email --get`)
# makes git parse the flag as the VALUE and silently *set* the key to the
# literal string `--get` (exit 0, no output). In a worktree this writes to
# the shared common .git/config and corrupts the author identity for every
# worktree of the repo. The safe form puts the flag first: `git config
# --get user.email`.
#
# What this guards: scans all tracked files for the dangerous ordering
# `git config <key> --get` and fails if any reappear. This is the only
# testable surface — the fix itself is documentation/prompt-template text,
# which the team Unit Test Standards exempt, but a grep guard is cheap
# insurance against the pattern creeping back into a skill or script.
#
# Known limitation (no silent cap): the pattern allows leading dash-flags
# before the key (e.g. `git config --global KEY --get` is caught) but does
# not attempt to model every git-config invocation. It targets the simple,
# recurring form our tooling actually uses. The one flag shape it does model
# is a flag that takes a separate value (`-f FILE`, `--file FILE`, `--blob
# BLOB`): `git config -f FILE --get KEY` is the SAFE form (git reads the
# value, verified on git 2.43), so the value must not be mistaken for the key.
#
# Allowlist: a line that intentionally *documents* the bad form (a teaching
# counter-example) can opt out by including the marker `footgun-allow` on the
# same line — e.g. an HTML comment in a markdown doc.
#
# Invoke: bash scripts/test_no-git-config-get-footgun.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SELF_REL="scripts/$(basename "$0")"

# ERE for the dangerous ordering: `git config`, optional leading dash-flags,
# then a key token that does NOT start with `-`, then a `--get*` read flag.
# Matches `git config user.email --get`; does NOT match the safe
# `git config --get user.email` (the token after `git config ` is a dash-flag).
PATTERN='git config([[:space:]]+-[^[:space:]]+)*[[:space:]]+[^[:space:]-][^[:space:]]*[[:space:]]+--get'

# `-f FILE`, `--file FILE` and `--blob BLOB` take their value as the next
# word, which the PATTERN would otherwise read as the key (so the safe
# `git config -f ~/.x --get k` looked like "key before --get"). ERE has no
# lookahead to exclude these flags from the leading-flag group, so fold each
# one and its value into a single dash token (`-f=VALUE`) before matching.
normalize_value_flags() {
    sed -E 's/([[:space:]])(-f|--file|--blob)[[:space:]]+[^[:space:]]+/\1\2=VALUE/g'
}

# True when the single line $1 holds the dangerous ordering.
is_dangerous() {
    printf '%s\n' "$1" | normalize_value_flags | grep -Eq "$PATTERN"
}

fail=0
pass=0

assert() {
    local cond="$1" label="$2"
    if [ "$cond" -eq 0 ]; then
        pass=$((pass + 1)); echo "  PASS $label"
    else
        fail=$((fail + 1)); echo "  FAIL $label"
    fi
}

echo "1) this guard parses as valid bash"
if bash -n "$0"; then
    pass=$((pass + 1)); echo "  PASS bash -n parses the guard"
else
    fail=$((fail + 1)); echo "  FAIL bash -n reported a syntax error"
fi

echo "2) regex sanity: dangerous form is detected"
is_dangerous 'git config user.email --get'
assert $? "key-before-flag ordering matches the pattern"

echo "3) regex sanity: leading flags before the key still caught"
is_dangerous 'git config --global user.email --get'
assert $? "'--global KEY --get' matches the pattern"
for line in 'git config -f ~/.x user.email --get' \
            'git config --file ~/.x user.email --get' \
            'git config --blob HEAD:x user.email --get'; do
    is_dangerous "$line"
    assert $? "'$line' matches the pattern"
done

echo "4) regex sanity: safe form is NOT a false positive"
if is_dangerous 'git config --get user.email'; then
    fail=$((fail + 1)); echo "  FAIL safe 'git config --get user.email' wrongly matched"
else
    pass=$((pass + 1)); echo "  PASS safe flag-before-key form is ignored"
fi

echo "5) regex sanity: plain set is NOT a false positive"
if is_dangerous 'git config user.email "you@example.com"'; then
    fail=$((fail + 1)); echo "  FAIL plain set wrongly matched"
else
    pass=$((pass + 1)); echo "  PASS plain 'git config <key> <value>' is ignored"
fi

echo "6) regex sanity: a value-taking flag before --get is NOT a false positive"
# `git config -f FILE --get KEY` reads: the value after -f/--file/--blob is not
# the key (verified: git prints the value and leaves FILE unchanged).
for line in 'git config -f ~/.x --get k' \
            'git config --file ~/.x --get k' \
            'git config --blob HEAD:x --get k' \
            'git config --global -f ~/.x --get-all k'; do
    if is_dangerous "$line"; then
        fail=$((fail + 1)); echo "  FAIL '$line' wrongly matched"
    else
        pass=$((pass + 1)); echo "  PASS '$line' is ignored"
    fi
done

echo "7) repo scan: no tracked file uses the dangerous ordering"
# git grep searches tracked files in the working tree. Exclude this guard,
# which embeds the dangerous string as test fixtures above, re-check each hit
# after folding value-taking flags, and drop any line carrying the
# `footgun-allow` marker (intentional teaching counter-examples).
matches="$(cd "$REPO_ROOT" && git grep -nE "$PATTERN" -- ":!$SELF_REL" 2>/dev/null \
    | normalize_value_flags | grep -E "$PATTERN" | grep -v 'footgun-allow')"
if [ -z "$matches" ]; then
    pass=$((pass + 1)); echo "  PASS no occurrences in tracked files"
else
    fail=$((fail + 1)); echo "  FAIL dangerous ordering found:"
    printf '%s\n' "$matches" | sed 's/^/    /'
fi

echo ""
echo "Passed: $pass  Failed: $fail"
[ "$fail" -eq 0 ]
