---
name: archive-pr
description: Archive the active OpenSpec changes in their own PR and merge it, within the repository's branch protection, once it is shown to be mechanical (on GitHub or Azure DevOps). Use before starting new work when openspec/changes/ holds an active change, or right after a change's PR merges.
argument-hint: "[--no-merge]"
---

# Archive PR

A change is archived after its PR merges, in a PR that holds only `openspec archive` output.
Such a PR needs no code review once it is verified mechanical against the current tip of the
default branch; the repository's own branch protection and policies still apply, required
approvals included, unless `archiveBypassReviewers` lets an Azure DevOps archive PR complete
past a minimum-reviewer count. The scripts do the work; you decide and report.

How it is shown depends on the host (`host` below):
- **GitHub:** the `sdd-checks` job shows `archive-mechanical: success`, any extra verdicts the
  repository names pass, and the same check passes when you re-run it yourself (Step 3).
- **Azure DevOps:** a PR build runs the PR's own pipeline YAML and scripts, so its verdict is
  advisory. The gate is your own re-run with the default branch's scripts. The completion then
  names the commit you verified, and is confirmed afterwards (Step 3A).

## Step 0: The default branch and the repository's settings

**The default branch.** The plugin's `sdd-default-branch.sh` finds it; its header states the
rule (origin's answer first, never a stale `origin/HEAD` over it).

The script is the plugin's own, never the repository's: `${CLAUDE_PLUGIN_ROOT}/scripts/sdd-default-branch.sh`.
If that path still reads literally `${CLAUDE_PLUGIN_ROOT}` or the file doesn't exist, Glob for
`cache/tzander-skills/sdd/*/scripts/sdd-default-branch.sh` under `~/.claude/plugins` (resolve
`~` to an absolute path first) and skip any candidate whose plugin folder (the parent of
`scripts/`) contains a `.orphaned_at` marker. If more than one remains, take the one whose
`.claude-plugin/plugin.json` has the highest `version`; if none remains, tell the user to
reinstall the plugin and stop. Run it from the repository as `bash "<path>"`, quoted: the path
can contain spaces.

It prints `default=<branch>`, `source=origin|clone|fallback` and `reason=`.
- If it exits non-zero, you're not in a git repository: report its message and stop.
- `source=origin`: that is the default branch.
- Any other source is a guess (`reason=` says why origin's answer wasn't used), and this skill
  opens and merges a PR against the branch. Tell the owner the branch, the source and the
  reason, and go on only once they confirm it or name another.

Below, `<default>` is that branch. Put it in single quotes in every command
(`--default '<default>'`).

**The settings.** Run `node scripts/sdd/sdd-config.mjs --json` from the default branch's
checkout. The settings that matter here:
- `host`: `github` (the default) or `azure-devops`. It picks Step 3 or Step 3A, and the tools
  you use: `gh` on GitHub; on Azure DevOps, `az` with the `azure-devops` extension, signed in
  with `az login` (opening and completing a PR go through `az rest`, which a PAT alone doesn't
  sign in), through `scripts/sdd/sdd-azure-pr.sh`. If the origin is
  on Azure DevOps (`dev.azure.com`, `*.visualstudio.com`) but `host` says `github`, or
  `scripts/sdd/sdd-azure-pr.sh` is missing, the repository's sdd files predate Azure DevOps
  support, or were set up for GitHub on purpose: ask the owner. If `package.json` records
  `"host": "github"`, `/sdd:init` keeps it, so the owner changes that setting first (or runs
  `/sdd:init --host azure-devops` once it's gone); otherwise re-running `/sdd:init` moves the
  repository to Azure DevOps. Then stop.
- `archiveVerdicts` (GitHub): more verdicts that must be `success` before merging, each a
  workflow file and a verdict line name (for example a repository's own pin check).
- `autoMerge`: when `false`, stop before merging (as with `--no-merge`) and leave the merge to
  the owner.
- `archiveBypassReviewers` (Azure DevOps): whether you may complete a verified archive PR past a
  "Minimum number of reviewers" policy (Step 3A). Off unless the repository turned it on.

If the command fails, the settings are invalid: report its message and don't merge.

## Step 1: Is there anything to archive?

1. On Azure DevOps, check `<default>` against Azure DevOps itself: `az repos show --org <org>
   --project <project> --repository <repository> --query defaultBranch` prints
   `refs/heads/<branch>`. origin can be a mirror that lags Azure DevOps, and git and `az` sign
   in separately. If the two differ, tell the owner both and stop.
2. Fetch `<default>`, and check whether an archive PR is already open: a PR **from a branch of
   this repository** (not a fork) whose branch starts with `archive/` (a title alone never makes one). If one
   is open, go to Step 3 (3A on Azure DevOps) with it; never open a second. Never adopt a PR
   from a fork: its author controls its workflows. On Azure DevOps,
   `bash scripts/sdd/sdd-azure-pr.sh find --default '<default>'` lists them (`pr=<id>`, or
   `pr=none`).
3. From a clean tree on the updated default branch, run
   `bash scripts/sdd/sdd-archive.sh active`. If it exits 0 and prints nothing, there's nothing to
   archive: say so and stop. If it exits with anything else, it couldn't read every active
   change: report its error and stop.

## Step 2: Archive and open the PR

1. Create a branch `archive/<first-change>[-and-more]` from the default branch.
2. Check that the repository's `scripts/sdd/sdd-archive.sh` is from sdd 0.4.3 or later:
   `grep -qF -- 'add -A -f -- openspec' scripts/sdd/sdd-archive.sh`. Those scripts change only
   when `/sdd:init` runs, and an older verify compares without ignored files, so it would fail
   the archive step 6 commits. If the grep finds nothing, tell the user to re-run `/sdd:init`
   (and merge that) first, and stop.
3. Check that nothing sits in `openspec/` yet: `git status --porcelain --ignored -uall --
   openspec` must print nothing. It lists untracked, modified and ignored files alike (`-uall`
   so a `status.showUntrackedFiles` setting can't hide one). Step 6 stages ignored files too, so
   one already there (an editor's swap file, `.DS_Store`, local notes) would be committed and
   fail verify. If it prints anything, report it and stop; never delete it yourself.
4. Run `bash scripts/sdd/sdd-archive.sh run`. It archives every active change in name order and
   stops at the first failure. On failure, report its output and stop. When it says that this
   checkout can't be archived as it is (a symbolic link, a submodule, an `OpenSpec/` folder), the
   default branch has to be fixed first, in a PR of its own. Any other archive that fails is a
   spec problem for its change. Neither is something to fix in the archive PR.
5. Check that the archive is all that changed, right before staging:
   `git status --porcelain -uall` must list only paths under `openspec/`, and
   `git status --porcelain --ignored -uall -- openspec` only what the archive wrote: the
   changes' folders leaving `openspec/changes/`, their dated folders under
   `openspec/changes/archive/`, and the main specs under `openspec/specs/` their deltas touch.
   If either lists anything else, report it and stop; never delete it yourself.
6. Stage with `git add -A -f -- openspec` (`-f`, so an ignore rule can't leave out a file the
   archive wrote; verify compares every one), and commit: `Archive <change>[, <change>…]`.
7. Verify locally before pushing:
   `bash scripts/sdd/sdd-archive.sh verify --base '<default>' --result HEAD`. It must end with
   `archive-mechanical: success`. A failure naming a stale pin means two changes edited the same
   requirement: the second one's delta was written against older text. Don't hand-merge it in
   the archive PR silently; report it, because that PR then needs the owner's review. A failure
   saying that the base can't be archived as it is is the default branch's, not this PR's: report
   what it names, which must be fixed there first.
   Unfinished tasks don't fail it: each change with any gets a `- note: ` line. Never tick them
   in the archive PR, which must hold only `openspec archive` output; the change is archived as
   it merged.
8. Push and open the PR against the default branch, titled `Archive <changes>`, its body listing
   the changes and saying it holds only `openspec archive` output. If verify printed any
   `- note: ` lines, add them under **Unfinished tasks**, verbatim, so the record shows what was
   left undone. On Azure DevOps, write the body to a file and run `bash
   scripts/sdd/sdd-azure-pr.sh open --default '<default>' --source <branch> --title "Archive
   <changes>" --description-file <file>`; it prints `pr=<id>`, and never sets auto-complete
   (auto-complete isn't pinned to a commit).

## Step 3 (GitHub): Wait for the verdicts, then merge

1. **Find the right run.** List the workflow runs for the PR's head commit and accept only one
   whose workflow **path** is `.github/workflows/sdd-checks.yml`, whose **event** is
   `pull_request_target`, and whose `head_sha` is the PR's current head. Any other run, even one
   named `sdd-checks` with a `checks` job, could come from a workflow the PR itself added, and
   its verdict means nothing. Wait for that run to finish.

   If that run ends with conclusion `startup_failure` and no jobs, and the repository is public
   (`gh api repos/<owner>/<repo> --jq .visibility` prints `public`), the likely cause is GitHub's
   default policy, which blocks `pull_request_target` in public repositories. The API doesn't
   give the reason; only the run's page does. There is then no CI verdict, so don't merge on
   your own re-run alone: report that cause, that the owner can allow the event in the
   repository's **Settings → Actions → Policies**
   (https://gh.io/securely-using-pull_request_target#default-policy-for-pull_request_target),
   and that the archive merges only with the owner's go-ahead (or once the policy is in place
   and a new run passes). Don't report a bare `verdict=none`, and never switch the workflow to
   `pull_request` to get a run.
2. **Read its verdict.** You can't read commit statuses: read the `checks` job's log through the
   Actions API (or `gh run view --log`), save it to a file unedited, and run
   `bash scripts/sdd/sdd-verdict.sh <log-file>` (in a repository whose scripts predate sdd 0.5.2,
   which has no `sdd-verdict.sh`: `bash scripts/sdd/sdd-archive.sh verdict <log-file>`, the same
   command). It counts only whole verdict lines, and
   accepts `success` only right after the `- compared base` line; `verdict=none` means no
   trustworthy verdict, so don't merge.
3. **Read each extra verdict** from `archiveVerdicts` the same way: a run of that workflow file,
   event `pull_request_target`, for the PR's head commit; then
   `bash scripts/sdd/sdd-verdict.sh --line <line> <log-file>` (or, without `sdd-verdict.sh`,
   `bash scripts/sdd/sdd-archive.sh verdict --line <line> <log-file>`). Each must be
   `verdict=success`.
4. If `verdict=success`, compare `base=` with the default branch's current tip
   (`git ls-remote origin '<default>'`). If they differ, the default branch moved after the job
   ran, and a re-run replays the old merge commit: update the PR branch from the default
   branch, push, and wait for the new verdicts.
5. **Re-run the check yourself** before merging, with the default branch's scripts, never the
   PR's: in a clean checkout of the default branch's tip, with its dependencies installed by
   `npm ci --ignore-scripts --include=dev` (the default branch's lock, reviewed when it merged: the one install `/sdd:archive-pr` runs itself, and only in that clean checkout), fetch the PR head (`git fetch origin pull/<n>/head`) and run
   `bash scripts/sdd/sdd-archive.sh verify --base <default tip> --result FETCH_HEAD`. It must end
   with `archive-mechanical: success` too. This doesn't depend on CI at all, so a forged or
   misread log can't merge the PR on its own.
6. If every verdict is `success`, the base is the current tip and your re-run passed, merge the
   PR **pinned to the head commit you verified** (the merge API's `sha`, or
   `gh pr merge --match-head-commit <sha>`), so a push after your checks makes the merge fail
   instead of merging unchecked commits. Merge without waiting for other jobs or a code review
   (branch protection still applies, and a merge it blocks is reported, not forced), unless
   `--no-merge` was given, `autoMerge` is `false`, or the user asked to merge themselves.
7. Otherwise don't merge: report the lines above each verdict that failed. The owner reviews the
   PR.

## Step 3A (Azure DevOps): Verify, then complete pinned to the verified commit

There is no trustworthy CI verdict to read here, so nothing in this step reads one: the PR
build ran the PR's own scripts. `scripts/sdd/sdd-azure-pr.sh merge` does the whole step, and
you act on its last line. Run it **from a clean checkout of the default branch's tip**, with its
dependencies installed by `npm ci --ignore-scripts --include=dev` (the default branch's lock, reviewed when it merged: the one install `/sdd:archive-pr` runs itself, and only in that clean checkout): that checkout's scripts and `package.json`
judge the PR, never the PR's own. `merge` refuses to run anywhere else.

```
bash scripts/sdd/sdd-azure-pr.sh merge --default '<default>' --pr <n> --message "Archive <changes>"
```

Add `--no-merge` when it was given, or when the user asked to merge themselves. Add
`--bypass-reviewers` only on a second run, after a first one ended `review`, and only when
`archiveBypassReviewers` is `true`.

In order, it: checks npm's record of the install in `node_modules` matches the default branch's
lock file (`node_modules` is ignored, so a clean checkout can still hold what a PR branch's
`npm ci` installed; on a mismatch it ends `failed` with the remedy to run); reads the PR
(`sdd-azure.mjs pr`: this repository, not a fork, no auto-complete, a safely named source
branch, into the default branch, no conflict; it waits while the merge is being computed, while
the PR still names an older head than its branch, or while its merge was computed against
another commit than the tip); checks the head is based on the default branch's tip (before that
last wait too, so a PR that is behind ends `behind` at once: Azure DevOps doesn't recompute its
merge until something is pushed to it); runs
`sdd-archive.mjs verify` against that tip, and goes on only when verify exits 0 and ends with
`archive-mechanical: success` right after its comparison of exactly that tip and head (a verify
that can't run ends `failed`); reads the policies, waiting while a build is queued or running;
reads the PR, its policies, the branch's policy configurations, the tip and the PR's branch on
`origin` again right before completing, and goes on only if the tip and the branch are still the
verified ones and Azure DevOps computed the PR's merge against the tip
(`lastMergeTargetCommit`: the API pins only the source); completes with the body
`sdd-azure.mjs complete-body` builds, through a PATCH to the repository's `pullrequests/<id>`;
and reads the PR until it is completed, confirming both the source and the target commit it
merged. The body is pinned to the verified head as `lastMergeSourceCommit`, names the merge
strategy the branch's "Require a merge strategy" policies allow (squash first: it lands one
commit, so the branch's intermediate commits, which verify doesn't judge, stay out of the
history; a policy that forbids squash brings them along), and deletes the source branch when it is
an `archive/` branch, which has no further use (any other branch is kept). A branch with a merge
commit is never rebased, since what lands could differ from what was verified. No completion goes past a reviewer who voted Reject or
Waiting for author, or a required reviewer who hasn't approved.

Act on its last line, `archive-pr: <state>`:
- `completed`: merged. Report it.
- `verified`: the archive is mechanical, and it stopped before completing, as asked.
- `behind`: the PR's branch is behind the default branch, the tip moved during the run, or the
  PR's merge was being recomputed or was computed against another commit than the verified tip.
  If the branch is behind, merge the default branch into it and push; then run it again. Where the
  policies only allow a rebase, that merge commit would be refused: with the owner's go-ahead,
  abandon the PR and make the archive again on a new branch from the tip. If it
  keeps ending `behind` (or `timeout`, waiting for the merge to be computed against the tip)
  while the branch isn't behind, `origin` may be a mirror that lags Azure DevOps: report it
  rather than pushing anything.
- `review`: only reviewer policies are unmet, still waiting for approvals (one a vote rejected
  is `refused`). Leave the PR open and report that it needs an approval: from the reviewers its
  "Required reviewers" policy names when the output says so (a group: any member's approval),
  else from anyone who counts. After it, running `/sdd:archive-pr` again checks everything again, and
  completes the PR if it still may. **Never approve or vote on the PR yourself.** If
  `archiveBypassReviewers` is `true`, you may run it again with `--bypass-reviewers`: it then
  bypasses only when the reviewer count is still the only unmet blocking policy (never a
  Required reviewers policy) and no reviewer
  stands against the PR. The bypass skips every policy at the moment Azure DevOps completes,
  so anything that changes in the seconds after its last read is bypassed too; say in the report
  that it was used. It needs the "Bypass policies when completing pull requests" permission.
- `refused`: report the `- ` lines above it. A failed verify means the PR isn't a mechanical
  archive of the default branch, or, when it says that the base can't be archived as it is, that
  the default branch must be fixed first: the owner reviews it. A failed or expired `sdd-checks` build,
  a vote against, or another unmet policy (a linked work item, comments, a status) is the
  owner's to resolve; it is refused at once, since waiting won't meet it. A push
  to the PR's branch after it was verified is refused too: someone is still working on it, so
  leave it to its owner, and never push to it or reset it yourself. For a branch with a merge
  commit where only a rebase is allowed, the owner chooses: allow squash in the policy, or have you
  abandon the PR and make the archive again on a new branch from the tip.
- `timeout`: Azure DevOps was still computing something (a merge, a build, the completion).
  A build that never starts may need queueing by hand. Report it; run again later.
- `unverified`: it completed with a source or target commit other than the ones verified. Say
  so first in the report, so the owner reviews what landed.
- `failed`: report the lines above it. If one says that the PR may have merged, say so first, and
  check the PR on Azure DevOps before running anything again. Don't retry a refused completion with other options.
  When verify couldn't run, or `node` or `az` is missing, say the problem is in running the
  check, not a verdict on the PR, with the remedy the output gives. Azure DevOps data sdd
  doesn't recognise (a reviewer vote other than 10, 5, 0, -5 or -10, say) also ends `failed`,
  never completing: report the line, which names the reviewer and the value.

Whenever a run that sent the completion ends other than `completed`, the output names a ref that
keeps the verified commit (completing deletes an `archive/` source branch): include it in the report.

The pin rests on Azure DevOps refusing a completion whose `lastMergeSourceCommit` isn't the
PR's current head; no test here can exercise that, which is why the final confirmation exists.
The target has no pin at all: a push to the default branch in the seconds between the last read
and the completion lands the PR on a target nobody verified, and only that confirmation
(`unverified`) catches it.

## Step 4: Report

The PR link, the changes archived, any unfinished tasks noted, your own re-run's result and
the base it was compared against, and whether it merged. On GitHub, each verdict too. On Azure
DevOps, the last state `sdd-azure-pr.sh` printed, whether a reviewer bypass was used, and the
completed source and target commits. Then the next work can branch from the updated default
branch.
