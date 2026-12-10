---
description: Guide a release of one of BGV's E41 apps (ROC, STC, Pre Tour Survey, Room Charge, Grand Central, PreArrival) - read-only pre-checks, the hand-off to ReleaseNotesGenerator, then the run, the prod gate and New Relic. Never pushes a tag, posts to Teams or approves a deploy.
argument-hint: "[app: roc|stc|pretour|rmchrg|gc|parive] [--after-tag <tag>] [--after-deploy <tag>]"
allowed-tools: Read, Grep, Glob, AskUserQuestion, mcp__azure-devops__pipelines_build, mcp__azure-devops__pipelines_run, mcp__azure-devops__pipelines_definition, mcp__azure-devops__pipelines_build_log, mcp__azure-devops__repo_pull_request, mcp__newrelic__execute_nrql_query, mcp__newrelic__get_entity
---

# Release an E41 app

You guide a developer through releasing one of BGV's E41 apps. You check, explain and hand off;
**the developer does every step that changes something.**

## Source of truth

Two Handbook pages own the process. Read both at the start of every run, and follow them where they
differ from this file: this file only says what to check and in what order.

- `Development-Workflow/Releasing-Applications.md`: the app table, Part A (tag apps), Part B (Grand
  Central), the gates.
- `Development-Workflow/Releasing-Applications/Release-Notes-Generation.md`: ReleaseNotesGenerator.

Find them in a local clone of the `handbook` repository (Glob `**/handbook/Development-Workflow/Releasing-Applications.md`
under the user's repos folder, the parent of the current repository). If there is none, ask the user
for the path, or read the files from the `handbook` repository in Azure DevOps (org `bgvone`, project
`BGV Development`). If the pages no longer match what a step below expects (an app renamed, a gate
added, the tool's flags changed), say so and follow the pages.

ReleaseNotesGenerator's `appsettings.json` (in the user's `ReleaseNotesGenerator` clone, usually a
sibling of the app's repository or `C:\repos\ReleaseNotesGenerator`) lists each app's repository,
tag prefix, `PipelineId` and `ProdEnvironmentId`. Read IDs from there rather than guessing.

## Hard rules

- **Never push a tag, post to Teams, queue or re-run a pipeline, approve, reject or cancel a run.**
  Do not call any `*_write`, `*_create_*` or run-queueing tool. Tell the user what to do and where.
- **Never read or print a secret**: health-check keys (`HealthCheckKeyTest`/`Prod`, `HealthCheck--Key`),
  the Teams webhook (`Channel:WebhookUrl`; never run `dotnet user-secrets list`), Key Vault secret
  values, New Relic keys. Readiness checks with a key are the user's to run.
- **Never switch, pull, stash or reset the user's checkouts.** `git fetch` and reading refs is fine.
- Label anything you infer rather than measured ("not observed", "assumed").
- Times: the gate window is Mountain time (`America/Denver`); ADO and New Relic report UTC. Give both.

## Step 0 - Which app

Use `$ARGUMENTS` if it names one. Otherwise match the current repository's name (from `git remote
get-url origin`) against the Handbook table and ReleaseNotesGenerator's `Apps`. If it matches none,
ask. **Medallion** is classic Releases (Handbook Part C): say so and stop. **Grand Central and
PreArrival** release by approving `DeployProd` on a `main` run, with no tag: skip tag-only checks
below and follow Handbook Part B.

`--after-tag <tag>` jumps to Step 3; `--after-deploy <tag>` jumps to Step 4.

## Step 1 - Pre-checks the tool does not do (all read-only)

Run these, then report them as one checklist with a verdict per line (pass / attention / the user's
to do). Run independent checks in parallel.

1. **Latest `main` run is green.** `git fetch origin main --tags` in the app's repository. List the
   pipeline's runs (`pipelines_build`, action `list`, `definitions: [<PipelineId>]`,
   `branchName: refs/heads/main`, newest first). Report the newest run's number, commit, result and
   time. Compare its commit with `origin/main`:
   - same commit: report its result. Result `succeeded` covers `Build -> DeployTest`; if it is
     `partiallySucceeded` or `failed`, find which stage went red (`get_status` issues, or the stage's log via `pipelines_build_log`) - a failed
     DeployTest does not stop the release, so the user must find out why before tagging.
   - older commit: say plainly that **no run has started for the merges since** (list them,
     `git log --oneline --first-parent <run commit>..origin/main`). A merge that touches only
     paths the pipeline excludes (for example `openspec/` only) starts no run by design; check the
     files with `git show --stat` and say which it is. Otherwise a run may still be queued: look
     again before tagging.
2. **Test readiness - the user runs it.** Give the Handbook's Step 2 command with the Test hostname
   from the Handbook's Environments page and the key left as a placeholder, plus the app's readiness
   checks from the Handbook table. Never fetch or fill in the key. Ask them to report the status code.
3. **Prod-config pre-flight since the last release.** The last release is the newest tag with the
   app's prefix that is an ancestor of `origin/main` (Room Charge counts up; others are dates).
   ReleaseNotesGenerator's `--unreleased` reads what prod actually has; if it disagrees, use its
   answer. Run:

       bash ${CLAUDE_PLUGIN_ROOT}/scripts/preflight.sh <app repo> <last tag> origin/main

   (If `${CLAUDE_PLUGIN_ROOT}` was not substituted, Glob `*/scripts/preflight.sh` under
   `~/.claude/plugins/cache/tzander-skills/release`.) It lists prod settings added, removed or
   unusable, new config keys and configuration reads, and health checks added or removed. Each line
   is a candidate, not a verdict: for each, say what the user must confirm (a value under `prod:`, a
   secret in `kv-<app>-p-26` - they add it by hand, a new check that will pass in prod, a removed
   setting to delete from the App Service by hand). Never list or read vault secrets yourself.
4. **Nothing about to move `main`'s tip.** In the app's repository:
   - `git ls-tree --name-only origin/main openspec/changes/` - any folder other than `archive`
     is an active OpenSpec change whose archive PR will land on `main` soon.
   - Active PRs into `main` (`repo_pull_request`, action `list`, status `Active`). Name each; call
     out archive PRs (titles starting `Archive`) and any set to auto-complete.
   If something may merge before the user tags, tell them: the tool tags `origin/main` as it is when
   they run it, so either wait for it or release the commit they checked. Handbook Step 4 covers
   tagging a specific commit.

Then stop and ask whether to continue. Anything red here is the user's call, not yours.

## Step 2 - Hand off to ReleaseNotesGenerator (the user runs it)

Give the commands from the Release-Notes-Generation page, filled in for this app, each in its own
block, from the user's ReleaseNotesGenerator folder:

1. `git pull` (the tool, not the app)
2. `dotnet run -- --unreleased` - read-only; check this app is in `Needs release:` and its commit
   list matches what you saw in Step 1.
3. `dotnet run -- <path to app repo> --dry-run` - previews the card and the tag. Check the tag name
   follows the Handbook (`<prefix>-release-YYYY.MM.DD`, `-2` for a second release that day; Room
   Charge's next counter).
4. `dotnet run -- <path to app repo> --teams` - posts the card and pushes the tag (or, for Grand
   Central and PreArrival, links the run to approve).

Explain that step 4 posts to Teams with their webhook and pushes the tag, which is why it is theirs
to run. Ask them to tell you the tag (or the linked run) when it is done.

## Step 3 - After the tag: the run and the prod gate

1. **Confirm a run started for the tag.** List the pipeline's runs (`branchName:
   refs/tags/<tag>`). The trigger lags two or three minutes: if none is there yet, say so and ask the
   user to tell you when to look again. **Never suggest queuing a second run** while the first may be
   coming: two runs both park on the prod Environment as separate approvals. Only if none has
   appeared well after that, point to the Handbook's manual-run note (`refs/tags/<tag>`, never
   `main`).
2. **DeployTest first.** When the run reaches the prod gate, report DeployTest's result. A red
   DeployTest does not block DeployProd; tell the user to find out why before approving.
3. **Approve only the newest waiting run.** If more than one run of this pipeline is waiting on the
   prod Environment, list them and say which is newest; the exclusive lock cancels older approved
   ones. Link the run; the approval is the user's.
4. **When it will deploy.** Work out, from the current Mountain time, when the Monday-Friday
   01:00-06:00 window next opens (an approval inside the window deploys now; on Friday after 06:00
   it goes Monday 01:00). Give the time in Mountain and UTC. Remind them that a run already parked
   on the window cannot be pushed through; the Handbook covers re-queueing.

## Step 4 - After the deploy: smoke and New Relic

1. Report DeployProd's result and its smoke (liveness, then readiness). The smoke hits the
   `*.azurewebsites.net` hostname: ask the user to open the vanity hostname themselves.
2. **New Relic, account 3356357.** The APM entity is named after the App Service
   (`app-<app>-p-26`; confirm with `get_entity`). Query:

       SELECT * FROM Deployment WHERE appName = 'app-<app>-p-26' SINCE 1 day ago
       SELECT count(*) FROM Transaction WHERE appName = 'app-<app>-p-26' SINCE '<DeployProd finish, UTC>' TIMESERIES 15 minutes

   The marker's version is the release tag. Early-morning deploys see little traffic: compare with the same hours on a previous weekday before calling a low count a problem. Both the marker and the agent fail quietly: a missing
   marker or zero transactions after the deploy is a finding even when the pipeline is green. Grand
   Central and PreArrival deploy outside the template: say whether you found an entity and a
   marker rather than assuming either.
3. **ROC only:** remind the user that a ported page goes live only when Leon or Brittany sets its
   Application Configuration row (Handbook Step 8).

If the New Relic tools are not connected, say so and give the user the two queries to run.

## Report

End each step with: what you checked and how (run IDs, commits, queries), what is the user's to do
next, and what you could not check.
