#!/usr/bin/env bash
# sdd smoke test, area texts: text the skills and the workflow must keep, and the README upgrade note.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh texts
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# /sdd:archive-pr checks for this exact text to tell a 0.4.3+ sdd-archive.sh from an older one.
grep -qF -- 'add -A -f -- openspec' "$T/sdd-archive.sh" || fail "sdd-archive.sh lost the text /sdd:archive-pr checks for"
# There it is only a comment: the call itself is in sdd-archive.mjs.
grep -qF -- "'add', '-A', '-f', '--', 'openspec'" "$T/sdd-archive.mjs" || fail "sdd-archive.mjs no longer stages ignored files"
grep -qF -- "grep -qF -- 'add -A -f -- openspec' scripts/sdd/sdd-archive.sh" "$SCRIPT_DIR/../skills/archive-pr/SKILL.md" \
    || fail "/sdd:archive-pr no longer checks the installed sdd-archive.sh"

# /sdd:spec-review's pass I (0.4.4): its three questions, its severity and its report line.
SR="$SCRIPT_DIR/../skills/spec-review/SKILL.md"
for t in '**I. Questions the code would answer by accident.**' '1. **New state in untouched requirements.**' \
         '2. **Cost on the target.**' '3. **Waits.**' 'a pass-I question the change leaves unanswered' 'Questions (pass I):'; do
    grep -qF -- "$t" "$SR" || fail "spec-review lost pass I text: $t"
done
pass "spec-review keeps pass I's questions, severity and report line"

# /sdd:spec-review pre-approves no git command (0.5.15): a grant for git log, diff or show also
# covers flags that write files or read outside the repository.
grep -q '^allowed-tools:' "$SR" || fail "spec-review has no allowed-tools line"
grep '^allowed-tools:' "$SR" | grep -q 'Bash(git' && fail "spec-review pre-approves a git command again"
pass "spec-review pre-approves no git command"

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

# 0.5.8: GitHub's default policy blocks pull_request_target in public repositories. The README,
# /sdd:init and /sdd:archive-pr name the fix, with GitHub's link.
link='https://gh.io/securely-using-pull_request_target#default-policy-for-pull_request_target'
for f in "$SCRIPT_DIR/../README.md" "$SCRIPT_DIR/../commands/init.md" "$SCRIPT_DIR/../skills/archive-pr/SKILL.md"; do
    grep -qF -- "$link" "$f" || fail "${f##*/} doesn't link GitHub's pull_request_target policy"
    grep -qF -- 'Settings → Actions →' "$f" || fail "${f##*/} doesn't say where the owner allows pull_request_target"
done
grep -qF -- '`startup_failure`' "$SCRIPT_DIR/../skills/archive-pr/SKILL.md" || fail "/sdd:archive-pr lost the startup_failure case"
pass "the README, /sdd:init and /sdd:archive-pr name the pull_request_target policy for public repositories"

# Every plugin.json version has its README upgrade note.
V=$(sed -n 's/.*"version": "\([^"]*\)".*/\1/p' "$SCRIPT_DIR/../.claude-plugin/plugin.json")
grep -qF -- "## Upgrading to $V" "$SCRIPT_DIR/../README.md" || fail "README has no '## Upgrading to $V' section"
pass "README has an upgrade note for $V"

# 0.5.0: no remedy anywhere in the plugin tells the agent to run a plain `npm install` or `npm ci`
# (they run install scripts, and `prepare` runs the checkout's OpenSpec), or to run an install
# itself. The lock-file remedy is `npm install --package-lock-only --ignore-scripts`; the install
# step is `npm ci --ignore-scripts --include=dev`, a person's decision. Shell and JS strings
# escape their backticks (\`npm install\`), so each backtick may follow a backslash. The README
# is scanned up to its upgrade notes (history); tests are exempt.
P="$SCRIPT_DIR/.."
BT='\\?`'
plain="run ${BT}npm (install|ci)${BT}|${BT}npm (install|ci)${BT} (first|there|yourself|and commit)|run it yourself to see|npm ci --ignore-scripts${BT}|\(or ${BT}npm ci${BT}\)"
current_readme() { awk '/^## Upgrading/ { exit } { print FILENAME ":" FNR ":" $0 }' "$1"; }
bad="$( {
    grep -rnE -- "$plain" "$P/hooks" "$P/template" "$P/commands" "$P/skills" "$P/scripts/sdd-init.sh" "$P/scripts/sdd-init-json.mjs" \
        "$P/../start-work/commands" "$P/../start-work/scripts" 2>/dev/null
    current_readme "$P/README.md" | grep -E -- "$plain"
    current_readme "$P/../start-work/README.md" | grep -E -- "$plain"
} | grep -v '/start-work/scripts/test_' || true)"
[ -z "$bad" ] || { echo "$bad"; fail "a remedy tells the agent to run a plain npm install or npm ci, or to install itself"; }
for f in "$P/template/scripts/sdd/openspec.sh" "$P/template/scripts/sdd/check-specs.mjs" "$P/template/scripts/sdd/sdd-archive.mjs" \
    "$P/template/scripts/sdd/sdd-specs.mjs" "$P/template/scripts/sdd/sdd-azure-pr.mjs" "$P/template/scripts/sdd/setup.sh" "$P/hooks/session-report.sh"; do
    grep -qF -- 'npm ci --ignore-scripts --include=dev' "$f" || fail "${f##*/} doesn't give the install step"
done
for t in "**Installing is a person's decision, unless \`/sdd:setup\` makes it.**" 'Never install any other way on' 'When it says `left-to-person`, once a person'; do
    tr '\r\n' '  ' < "$P/template/.claude/sdd-workflow.md" | sed 's/  */ /g' | grep -qF -- "$t" || fail "sdd-workflow.md lost the install rule: $t"
done
# Each answer sdd-setup.sh gives is explained in the skill, and every error about a missing OpenSpec
# names the command.
for t in ready left-to-person incomplete failed; do
    grep -qF "sdd-setup: $t" "$P/scripts/sdd-setup.sh" && grep -qF -- "- \`sdd-setup: $t\`" "$P/skills/setup/SKILL.md" || fail "/sdd:setup and its script disagree on '$t'"
done
grep -qF 'scripts/sdd-setup.sh"' "$P/skills/setup/SKILL.md" || fail "/sdd:setup doesn't run its script"
bad="$(grep -rnE "OpenSpec is not installed( in [^.]*)?\. " "$P/template" | grep -v 'Run /sdd:setup' || true)"
[ -z "$bad" ] || { echo "$bad"; fail "an error about a missing OpenSpec doesn't name /sdd:setup"; }
grep -qF '`/sdd:setup` installs the pinned OpenSpec CLI, when' "$P/commands/init.md" || fail "/sdd:init's next steps don't name /sdd:setup"
grep -qF -- 'Never get past `left-to-person` by yourself' "$P/skills/setup/SKILL.md" || fail "/sdd:setup lost its limit"
pass "no remedy tells the agent to run a plain npm install or npm ci, or to install itself"

# Every git call given a revision from a variable ends git's options before it, so a value that
# starts with `-` is never read as an option (check-specs.mjs, sdd-archive.mjs and sdd-specs.mjs
# also verify each revision with `rev-parse --verify` before using it). A line-based check:
# a call split over lines, or a revision passed unquoted or through an array, isn't seen.
eoo_scan() {
    local sh=() mjs=() f
    for f in "$@"; do case "$f" in *.sh) sh+=("$f") ;; *.mjs) mjs+=("$f") ;; esac; done
    if [ ${#sh[@]} -gt 0 ]; then
        grep -nE 'git .*(rev-parse|diff|ls-tree|cat-file|show|merge-base|worktree add)[^|)]*"\$' "${sh[@]}" \
            | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#|--end-of-options|--show-toplevel|--git-path|--git-dir|--git-common-dir|--is-inside' || true
    fi
    if [ ${#mjs[@]} -gt 0 ]; then
        grep -nE "(git|runGit)\([^)]*'(rev-parse|diff|ls-tree|cat-file|show|merge-base)'|'worktree', 'add'" "${mjs[@]}" \
            | grep -vE -- "--end-of-options|--show-toplevel|--git-path|--git-common-dir|--is-inside|--no-index" || true
    fi
    # Without --verify, rev-parse prints --end-of-options back as a line of its output.
    grep -nE "rev-parse.*--end-of-options|'rev-parse'.*'--end-of-options'" "$@" | grep -v -- '--verify' || true
}
# The check finds what it is for: each of these lines must be reported.
fx="$TMP_ROOT/eoo-fixture"
mkdir -p "$fx"
cat > "$fx/bad.sh" <<'ENDOFFIXTURE'
x="$(git -C "$root" rev-parse --verify "$rev^{commit}")"
git -C "$root" diff --stat "$a" "$b"
git -C "$root" worktree add -q --detach "$dir" "$commit"
y="$(git rev-parse --short --end-of-options "$rev")"
ENDOFFIXTURE
cat > "$fx/bad.mjs" <<'ENDOFFIXTURE'
const a = git(['ls-tree', '-r', ref, '--', 'openspec'])
const b = git(['worktree', 'add', '--detach', dir, ref])
ENDOFFIXTURE
[ "$(eoo_scan "$fx/bad.sh" "$fx/bad.mjs" | wc -l | tr -d ' ')" = 6 ] || { eoo_scan "$fx/bad.sh" "$fx/bad.mjs"; fail "the --end-of-options check misses a call it is for"; }
eoo="$(eoo_scan "$T"/*.sh "$T"/*.mjs "$P"/hooks/*.sh "$P"/scripts/*.sh "$P"/scripts/*.mjs "$P"/cloud-setup.sh)"
[ -z "$eoo" ] || { echo "$eoo"; fail "a git call takes a revision without --end-of-options (or rev-parse without --verify)"; }
pass "every git call given a revision from a variable has --end-of-options before it"

# One Node range everywhere it is stated.
range='^22.13.0 || >=23.5.0'
for f in "$P/scripts/sdd-init.sh" "$P/scripts/sdd-init-json.mjs" "$P/hooks/session-report.sh" "$P/README.md" "$P/commands/init.md" "$P/template/scripts/sdd/sdd-archive.mjs"; do
    grep -qF -- "$range" "$f" || fail "${f##*/} doesn't state the Node range $range"
done
bad="$(grep -rnE '>= ?20\.19|node \(>=' "$P/scripts/sdd-init.sh" "$P/scripts/sdd-init-json.mjs" "$P/hooks" "$P/README.md" "$P/commands" "$P/template" || true)"
[ -z "$bad" ] || { echo "$bad"; fail "an old Node minimum is still stated"; }
# The old range ends with the new one, so it is looked for by itself. It stays where sdd-init
# recognises it, and in the note on the version that introduced it.
bad="$(grep -rnF '^20.19.0 ||' "$P" --include='*.sh' --include='*.mjs' --include='*.md' --include='*.yml' --exclude-dir=areas --exclude-dir=node_modules \
    | grep -vE '/sdd-init-json\.mjs:[0-9]+:const OLD_NODE_RANGE = |/README\.md:[0-9]+:- \*\*`engines\.node` is `' || true)"
[ -z "$bad" ] || { echo "$bad"; fail "sdd's old Node range is still stated"; }
pass "the Node range is the same everywhere"

# An archive PR needs no code review once verified mechanical, and the repository's own branch
# protection and policies still apply (bar the opt-in Azure DevOps reviewer-count bypass):
# nothing says it merges "without review" (only "without code review"), in any wording.
bad="$(grep -rniE 'merg(e|es|ed|ing) without (a |any )?review|without waiting for (other jobs or )?review' \
    "$P/template" "$P/skills" "$P/commands" "$P/README.md" "$P/../../.github" || true)"
[ -z "$bad" ] || { echo "$bad"; fail "text says an archive PR merges without review"; }
rule="still apply, required approvals included, unless \`archiveBypassReviewers\` lets an Azure DevOps archive PR complete past a minimum-reviewer count"
for f in "$P/template/.claude/sdd-workflow.md" "$P/template/scripts/sdd/sdd-archive.mjs" "$P/skills/archive-pr/SKILL.md" "$P/README.md"; do
    tr '\r\n' '  ' < "$f" | sed 's/[#*] */ /g; s|// | |g; s/  */ /g' | grep -qF -- "$rule" || fail "${f##*/} doesn't state the archive rule"
done
pass "every text says an archive PR is verified mechanical and the repository's policies still apply"

# What the installed scripts point to exists in an installed repository: not the plugin's
# README, and .npmrc only as "any .npmrc".
bad="$(grep -rnE 'README: |README\.md#|, \.npmrc and|`\.npmrc` and' "$P/template" || true)"
[ -z "$bad" ] || { echo "$bad"; fail "an installed file points to something an installed repository doesn't have"; }
pass "installed files point only to what an installed repository has"

# The README's OpenSpec commands run: OpenSpec isn't on PATH, and settings alone generate nothing.
bad="$(grep -nE '`openspec (config|update)' "$P/README.md" "$T"/*.mjs "$T"/*.sh || true)"
[ -z "$bad" ] || { echo "$bad"; fail "a command to run names an openspec that isn't on PATH: use bash scripts/sdd/openspec.sh"; }
note="$(tr '\r\n' '  ' < "$P/README.md" | sed 's/  */ /g')"
printf '%s' "$note" | grep -qF 'run `bash scripts/sdd/openspec.sh config profile core` and `bash scripts/sdd/openspec.sh config set delivery both`, then `bash scripts/sdd/setup.sh`' || fail "the README's remedy for a narrowed profile"
for f in "$P/README.md" "$T/setup.sh"; do
    grep -qF 'openspec/config.yaml' "$f" && grep -qi 'markers' "$f" || fail "${f##*/} doesn't say what else openspec init writes"
done
pass "texts give OpenSpec commands that run, and say what else generating skills writes"
