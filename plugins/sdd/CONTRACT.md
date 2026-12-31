# The sdd plugin's contract

**Status: draft, for the owner's review.** What the plugin's scripts promise, what they don't, and
the rules every one of them follows. It is for people and agents who change the plugin; the
[README](README.md) is for those who use it. Where a script and this page disagree, one of them is
wrong: fix the script, or change this page on purpose.

## Protected, and from whom

Text and files in a branch or PR are **untrusted**. The default branch as origin has it, the
installed plugin, and the user's own machine are **trusted**. The plugin promises:

- **P1. Only a mechanical archive merges without code review.** `/sdd:archive-pr` merges only what
  re-running `openspec archive` on the default branch's tip reproduces exactly.
- **P2. Reading a branch never runs its code.** This covers the session hook, `/sdd:setup` until it
  has compared the install files, and CI on GitHub.
- **P3. No false success.** A check that couldn't run, was stopped or lost its output never passes.
- **P4. The user's things stay as they were.** Nothing outside the repository is written but
  temporary files, and settings the repository chose are kept, with a warning.

Local git settings (filters, hooks, sparse checkouts, `GIT_DIR`) count as accidents, not attacks:
they must not change a verdict, but whoever set them isn't an opponent.

## Not promised

A finding that needs one of these is closed by pointing here:

- A branch's own `.claude/settings.json`, which Claude Code applies at session start.
- Running a branch's own scripts by hand, such as `npm run spec:pin`: that runs its code.
- Code that rewrote `node_modules`, or npm's record in it, in place.
- An attacker who controls origin, the user's `PATH`, account or machine. A `git` in the repository's
  `node_modules/.bin` is included, since `npm run` puts that folder on `PATH`.
- CI verdicts on Azure DevOps, which are advisory: the PR's own scripts print them.
- The seconds between the last read and an Azure DevOps completion. A mismatch is reported
  afterwards as `unverified`, not prevented.
- Azure DevOps Server (on-premises), and an OpenSpec version other than `sdd-init.sh`'s default,
  the only one the tests run.

## Platforms

Linux, macOS (including bash 3.2 and no `timeout`) and Windows with Git Bash. Node.js
`^22.13.0 || >=23.5.0`. On Windows starting a process is slow, so a script that runs often or starts
many programs is written in Node, and its `.sh` only starts it.

## What an ending means

| Exit status | Meaning |
|---|---|
| 0 | Success, or nothing to do |
| 1 | Checked, and the answer is no |
| 2 | Usage error; nothing was read, and no verdict is printed |
| 3 | Couldn't check. Never read as a yes, nor as a no about the PR |
| 128+n | Stopped by signal n |

A check's verdict is its last line, `<name>: <state>`. **A missing verdict is a failure**, whatever
the exit status. Text from a branch never starts a line. A script that differs says so in its header:

- `sdd-azure-pr.sh` exits only 0, 1 or 2; its `archive-pr: <state>` line has the detail.
- `sdd-setup.sh` uses 1 for `left-to-person` and 3 for `incomplete` or `failed`.
- `setup.sh`, `cloud-setup.sh` and the session hook always exit 0 and report problems as text.
  `sdd-github.mjs` does too, except for a usage error.

## Rules for every script

Use the shared helper; don't write a second one. "Known gaps" are places that break the rule today.

| # | Rule | Helper | Known gaps |
|---|---|---|---|
| R1 | Never read or write through a link from the repository, except a linked `CLAUDE.md` whose target is inside it | `commitFlaws`, `indexFlaws` | G1, G2 |
| R2 | Never run a program found in the repository or a `node_modules/.bin` | `gitFromPathOnly`, `findBash`, `findAz` | |
| R3 | OpenSpec's code gets only the environment names it needs | `openspecEnv` | G3 |
| R4 | git works on the folder the script chose, whatever the environment says | `cleanEnv`, `AT_TOP` | G4 |
| R5 | A temporary checkout holds the commit as it is: no filters, hooks or sparse patterns | `WHOLE_CHECKOUT`, `NO_HOOKS`, `withoutFilters` | G5 |
| R6 | A stopped run removes its scratch files, ends what it started, and says what it may already have done | `scratchFolder` | G6 |
| R7 | Every call that can hang has a time limit, and nothing waits for a prompt | none shared | G7 |
| R8 | Text from a branch is quoted, with workflow commands broken | `neutralise`, `clean`, `shown` | |
| R9 | An answer is read from standard output alone, and only in exactly the expected form | `idIn`, `gateProblems` | |

### Known gaps

G1 to G6 were reproduced at 0.5.18, on Linux with the tests' stub OpenSpec. G7 and G8
were read from the code.

- **G1.** `sdd-specs.mjs pin` writes through a linked `base-pins.json`, over a file outside the
  repository.
- **G2.** `sdd-init.sh` writes through a linked `package.json`, `.gitignore` or `scripts/`.
- **G3.** `sdd-specs.mjs` loads OpenSpec's parsers into its own process, so they see everything in
  the environment, such as `AZURE_DEVOPS_EXT_PAT`. `sdd-archive.sh verify` reaches them too.
- **G4.** `sdd-azure.mjs remote` obeys `GIT_DIR`, so it can name another repository's origin.
  `sdd-init.sh` calls it that way; `sdd-azure-pr.sh` clears the variable first.
- **G5.** `sdd-specs.mjs spec-diff` runs this clone's smudge filters, so its diff can differ from the
  commit.
- **G6.** `sdd-specs.mjs spec-diff`, when terminated, leaves its scratch folders and a registered
  worktree, and the `openspec` it started goes on.
- **G7.** No time limit on: `check-specs.mjs`; git in `sdd-specs.mjs`; `openspec archive` in
  `sdd-archive.sh run`; `npm ci` and the skill generation in `setup.sh`. In CI
  the job's 15 minutes are the only limit.
- **G8.** `sdd-archive.sh run` exits 1, not 3, when OpenSpec isn't installed.

## Changing the plugin

1. **Name the promise or rule a finding breaks.** If there is none, it is a non-goal, an ordinary
   bug, or a reason to change this page first.
2. **Fix the rule, not the script.** Check every script against that rule in the same PR, and put
   the fix in the shared helper.
3. **Test the rule once per script it applies to**, and see the test fail without the fix.
4. **Close or add gaps here** in the same PR.

## For the owner to decide

- Are the non-goals right? Most restate limits the README or a script's header already gives. New
  here: running a branch's scripts by hand, an attacker on the user's machine, and other OpenSpec
  versions.
- G1 and G2 need someone to run sdd on a branch with a planted link. For G1 that
  also runs the branch's scripts, which is a non-goal above. Fix them, or accept them?
- Should R7 cover commands a person runs and can stop with Ctrl+C, or only CI and unattended runs?
