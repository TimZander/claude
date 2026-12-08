#!/usr/bin/env bash
# sdd smoke test, area texts: text the skills and the workflow must keep, and the README upgrade note.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh texts
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# /sdd:archive-pr checks for this exact text to tell a 0.4.3+ sdd-archive.sh from an older one.
grep -qF -- 'add -A -f -- openspec' "$T/sdd-archive.sh" || fail "sdd-archive.sh lost the text /sdd:archive-pr checks for"
grep -qF -- "grep -qF -- 'add -A -f -- openspec' scripts/sdd/sdd-archive.sh" "$SCRIPT_DIR/../skills/archive-pr/SKILL.md" \
    || fail "/sdd:archive-pr no longer checks the installed sdd-archive.sh"

# /sdd:spec-review's pass I (0.4.4): its three questions, its severity and its report line.
SR="$SCRIPT_DIR/../skills/spec-review/SKILL.md"
for t in '**I. Questions the code would answer by accident.**' '1. **New state in untouched requirements.**' \
         '2. **Cost on the target.**' '3. **Waits.**' 'a pass-I question the change leaves unanswered' 'Questions (pass I):'; do
    grep -qF -- "$t" "$SR" || fail "spec-review lost pass I text: $t"
done
pass "spec-review keeps pass I's questions, severity and report line"

# The UAT rule (0.4.5): the flow keeps its four parts.
WF="$SCRIPT_DIR/../template/.claude/sdd-workflow.md"
for t in '**A UAT costs the owner as little time and attention as possible.**' '**One action sets it up:**' \
         '**Only the questions only the owner can answer,**' '**Measurements are benches, not UAT steps:**' \
         '**The builder checks the kit first**'; do
    grep -qF -- "$t" "$WF" || fail "sdd-workflow.md lost the UAT rule's text: $t"
done
pass "sdd-workflow.md keeps the UAT rule"

# Open tasks without CI (0.4.9): the rule doesn't promise a tasks-open list nothing produces.
grep -qF -- "where nothing runs it (an Azure DevOps repository whose \`sdd-checks\` pipeline isn't wired up)," "$WF" \
    || fail "sdd-workflow.md lost the open-tasks-without-CI case"
grep -qF -- "CI lists a change PR's open tasks" "$WF" && fail "sdd-workflow.md says CI always lists open tasks"
pass "sdd-workflow.md covers open tasks where no CI runs sdd-checks"

# Every plugin.json version has its README upgrade note.
V=$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' "$SCRIPT_DIR/../.claude-plugin/plugin.json")
grep -qF -- "## Upgrading to $V" "$SCRIPT_DIR/../README.md" || fail "README has no '## Upgrading to $V' section"
pass "README has an upgrade note for $V"
