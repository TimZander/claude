---
name: conformance-review
description: Review an applied OpenSpec change's code against its spec - does the code do what the changed requirements say, and nothing they don't, and would its tests catch a regression. Lighter than a general code review; use after /opsx:apply and before opening the change's PR.
argument-hint: "<change-name> [--base <branch>]"
context: fork
agent: general-purpose
background: false
allowed-tools: Read, Grep, Glob, Bash
---

# Conformance review

The spec was reviewed for intent before any code was written. This review checks the code
against that spec, and nothing else: **conformance** (the code does what the spec says),
**sufficiency** (the spec covers everything the code does that matters), and whether the tests
would catch a regression. It is not a general code review: no style, naming or design-taste
findings.

You are a **fresh reviewer**: work only from the files and the diff, not from anything said
about the change in conversation.

## Rules

- **Read-only.** Never edit the working tree you were started in. The spot check (step 4)
  breaks code only in a throwaway worktree of its own.
- Report only findings you can point to with `file:line`.
- At most **15 findings**. Two severities: **hard fail** (the code or a test is wrong against
  the spec, or real harm) and **soft fail** (a gap that should be fixed before merge). If you
  have more, keep the most severe and say how many you dropped.

## Inputs

- `<change>`: the argument; if empty, the only active folder in `openspec/changes/` other than
  `archive/`.
- `<base>`: `--base` if given, used as given (the script below isn't run). Otherwise the
  default branch, from the plugin's `sdd-default-branch.sh`; its header states the rule
  (origin's answer first, never a stale `origin/HEAD` over it). Asking origin is a network
  call; it never prompts, and gives up after about 20 seconds where `timeout` exists.

  The script is the plugin's own, never the repository's: `${CLAUDE_PLUGIN_ROOT}/scripts/sdd-default-branch.sh`.
  If that path still reads literally `${CLAUDE_PLUGIN_ROOT}` or the file doesn't exist, Glob for
  `cache/tzander-skills/sdd/*/scripts/sdd-default-branch.sh` under `~/.claude/plugins` (resolve
  `~` to an absolute path first) and skip any candidate whose plugin folder (the parent of
  `scripts/`) contains a `.orphaned_at` marker. If more than one remains, take the one whose
  `.claude-plugin/plugin.json` has the highest `version`; if none remains, tell the user to
  reinstall the plugin and stop. Run it from the repository as `bash "<path>"`, quoted: the path
  can contain spaces.

  It prints `default=<branch>`, `source=origin|clone|fallback` and `reason=`; a non-zero exit
  means you're not in a git repository: say so and stop. Any source but `origin` is a guess:
  say in the report which branch it gave and the `reason=`. The name may exist only on origin
  (a renamed default branch), so run `git fetch origin '<default>'` (it updates remote-tracking
  refs only) and use `origin/<default>` as `<base>`. If the fetch fails, use `origin/<default>`
  if it exists, else `<default>`, and say which in the report.
- The change's `proposal.md`, `design.md`, `tasks.md` and deltas; the main spec of every
  capability a delta touches; `openspec/conventions.md`; the repo's `CLAUDE.md`.
- The code diff: `git diff '<base>'...HEAD -- . ':!openspec/'`, with `<base>` single-quoted.

## Step 1: Scenario map

List every ADDED or MODIFIED requirement and each of its scenarios. For each scenario, find the
test that exercises it: a test that cites the requirement or scenario, or plainly asserts its
THEN. Record `scenario → test (file:line) | none`. Also list REMOVED requirements and the code
and tests that implemented them.

## Step 2: Conformance

For each scenario, read the code path its WHEN drives and check that it yields the THEN.
Findings:
- a scenario with no test (**hard fail**);
- a test that doesn't assert the THEN it claims, or asserts something else (**hard fail**);
- code that does something different from the scenario (**hard fail**);
- a removed requirement whose code or tests are still there (**soft fail**).

## Step 3: Sufficiency

Walk the code diff and list behaviour a user, caller or operator could observe that no
requirement covers: a new output, error, default, limit, ordering, file, route, header or side
effect. For each, decide:
- **refactor**: no observable change, so no finding;
- **spec gap**: observable and unspecified, so a finding (**soft fail**, or **hard fail** when
  it decides something the owner should, such as data loss, privacy or cost).

## Step 4: Spot check (mutation)

Reading a test is not proof it can fail. Pick the **3 scenarios with the most risk**:
behaviour that loses or corrupts data, gates something, or that review found hardest to test.

Do it in a **throwaway worktree**, never in the checkout you were started in: the session that
invoked you may be editing those files while you work.

1. Create it at the commit under review: `git worktree add --detach <tmp>/spot HEAD`, with
   `<tmp>` from `mktemp -d`. Uncommitted work isn't in it: if `git status --porcelain` shows
   changes to code, say the spot check ran on `HEAD` without them.
2. Give it the dependencies the tests need without installing anything: symlink each untracked
   dependency folder the repo uses (`node_modules`, `.venv`, `venv`) from the main checkout
   into the worktree. If the tests still can't run there, skip the spot check and say why.
3. For each scenario: in the worktree, break the smallest piece of code that implements it (a
   condition, a return value, a line); run only that scenario's test (the repo's test command
   filtered to it); record whether it failed; then `git -C <tmp>/spot checkout -- .` before the
   next one.
4. Remove the worktree: `git worktree remove --force <tmp>/spot`, then delete `<tmp>`.

A test that still passes with its code broken is a **hard fail** (vacuous test). Also flag, from
reading, tests whose values give the same result under the rule and a plausible wrong rule
(**soft fail**), and tests that pin values of real content rather than a fixture (**soft fail**).

## Step 5: Spec-blind risks

Only what would cause real harm and the spec can't be expected to state: a security hole
(injection, secrets, unsafe input handling), data loss, a cache or deploy that keeps serving the
old behaviour, a failure left silent. No performance or style findings unless they break a
requirement.

## Report

```
## Conformance review: <change> (<base>...HEAD)

Scenarios: <n>, with tests: <n>; untested: <list or none>
Spot check: <scenario → test: fails when broken | STILL PASSES> (x3, or why skipped)

| ID | Severity | Location | Requirement | Finding | Route |
|----|----------|----------|-------------|---------|-------|

Counts: hard fail <n>, soft fail <n>
Verdict: <conforms | conforms with gaps | does not conform>
```

**Requirement** is the requirement's name or ID, or `unspecified`. **Route** says where the fix
goes, for `/sdd:spec-fix`:
- `spec`: the spec is missing, wrong or ambiguous: a delta first, then test, then code;
- `test`: the spec is right and the code may be, but the test can't show it;
- `code`: the spec and test are right and the code is not.

Use stable IDs (`C1`, `S1`, `M1`, `R1` for conformance, sufficiency, mutation, risk).
