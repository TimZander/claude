---
description: Guide a release of one of BGV's E41 apps (ROC, STC, Pre Tour Survey, Room Charge, Grand Central, PreArrival) - read-only pre-checks over every PR merged since the last release, the hand-off to ReleaseNotesGenerator, then the run, the prod gate and New Relic. Never pushes a tag, posts to Teams or approves a deploy.
argument-hint: "[app: roc|stc|pretour|rmchrg|gc|parive] [--after-tag <tag> | --after-run <run id>] [--after-deploy <tag or run id>]"
allowed-tools: Read, Grep, Glob, AskUserQuestion, ToolSearch, mcp__azure-devops__pipelines_build, mcp__azure-devops__pipelines_run, mcp__azure-devops__pipelines_definition, mcp__azure-devops__pipelines_build_log, mcp__azure-devops__repo_pull_request, mcp__newrelic__execute_nrql_query, mcp__newrelic__get_entity
---

# Release an E41 app

You guide a developer through releasing one of BGV's E41 apps. You check, explain and hand off;
**the developer does every step that changes something.**

## Source of truth

The Handbook owns the process. Read both pages at the start of every run, and follow them where they
differ from this file: this file says what to check, in what order, and how to report it.

- `Development-Workflow/Releasing-Applications.md`: the app table, "Part A" (tag apps), "Part B"
  (Grand Central), the production gates, the release window.
- `Development-Workflow/Releasing-Applications/Release-Notes-Generation.md`: ReleaseNotesGenerator.
- `Platform/Environments.md`: hostnames, New Relic entity names.

Find them in a local clone of the `handbook` repository: Glob
`**/handbook/Development-Workflow/Releasing-Applications.md` under the folder that holds the user's
clones (the parent of the main worktree: `git rev-parse --path-format=absolute --git-common-dir`,
then up two levels). If there is none, ask for the path; the pages are also in the `handbook`
repository of Azure DevOps project `BGV Development`. Refer to Handbook sections by title, not by
step number. If a page no longer matches what this file expects (an app renamed, a gate added, a
flag changed), say so and follow the page.

**Each app's own pipeline YAML** decides the per-app facts below; read it rather than assume. It is
the `azure-pipelines*.yml` at the app repository's root (ROC's is `azure-pipelines-roc.yml`). From
it take: the trigger's `paths: exclude`, whether DeployProd waits for DeployTest (`dependsOn` and
`condition`), `newRelicAppName` (template apps leave it to the App Service name, `app-<app>-p-26`),
and `customDomain`.

**ReleaseNotesGenerator** (the user's clone, usually a sibling of the app's clone or
`C:\repos\ReleaseNotesGenerator`): `git fetch` it and read `git show origin/main:appsettings.json`,
not the working copy, which may be behind. Its `Apps` entry gives the app's repository, release kind
(`Tag` or `Approval`), tag prefix and scheme, and `PipelineId`. Never read its user-secrets. If you
can't find the clone, ask for the path.

## Hard rules

- **Never push a tag, post to Teams, queue, re-run, approve, reject or cancel a run.** Don't call
  any `*_write`, `*_create_*` or run-queueing tool. Say what the user should do, and where.
- **Never read or print a secret**: health-check keys, the Teams webhook, Key Vault secret values,
  New Relic keys, appsettings values. Commands that need one are the user's to run.
- **Never switch, pull, stash or reset the user's checkouts.** Fetching and reading refs is fine.
- **Every Azure DevOps call passes `project: "BGV Development"`.** If an Azure DevOps or New Relic
  tool is not loaded, load it with ToolSearch. If it is not connected, say which steps you could
  not check and give the user what to look at instead; never guess a result.
- **Label what you did not see.** The Azure DevOps tools here read runs, results, issues and logs;
  they do not show stage-by-stage results, Environment approvals or checks. Say "inferred" or
  "open the run page to see" for those, never state them as fact.

## How to write each message

Every step's report has the same shape, so the user can scan it:

```
### Step <n> - <title>

| | Check | Result |
|---|---|---|
| ✅ | <what was checked> | <what you found, with the evidence: run 28854, commit b3ad42f, PR 5813> |
| ⚠️ | ... | <what is wrong or unknown, and what it means for this release> |
| 👤 | ... | <the user's to do> |

**Next:** <one sentence: what the user does now, or the question you are waiting on>
```

- ✅ checked and fine. ⚠️ needs the user's attention before going on. 👤 only the user can do it
  (a command with a secret, an approval, a look at a page). ❓ could not be checked, and why.
- **Plain words.** Say "the newest commit on main", not "the tip". Name runs by number and link
  them; name commits by short hash and PRs by number and title.
- **Commands the user runs** go in their own fenced `powershell` block, one command per block,
  with every placeholder filled in (paths, tag, hostname). The Handbook's release commands run in
  PowerShell: write `curl.exe`, not `curl`, which Windows PowerShell 5.1 aliases to
  Invoke-WebRequest.
- **Times:** Mountain and UTC together, labelled: `01:00 MST (America/Denver) / 08:00 UTC`. Azure
  DevOps and New Relic report UTC.
- **Script output** that names `the prod app` or `the prod vault`: give the real names
  (`app-stc-p-26`, `kv-stc-p-26`) when you relay it.

## Step 0 - Which app, and from where

1. **The app.** Use the app named in `$ARGUMENTS`; else the prefix of a tag given to `--after-tag`
   or `--after-deploy`; else match `git remote get-url origin` against the Handbook table and
   ReleaseNotesGenerator's `Apps`. If nothing matches, ask. **Medallion** releases from classic
   Releases ("Part C"): say so and stop.
2. **Its release kind.** `Tag` apps (ROC, STC, Pre Tour Survey, Room Charge) release from a pushed
   tag. `Approval` apps (Grand Central, PreArrival) release by approving DeployProd on a `main` run;
   they have no tag, and every tag-specific step below names what they do instead.
3. **The app's clone.** The current repository if it is the app's; else ask for the path.
4. **The last release: what prod has.** The authority is ReleaseNotesGenerator's `--unreleased`,
   which reads prod's deployments (a tag that has not reached prod is unreleased). It runs in Step 2,
   so start from a candidate and confirm it there:
   - Tag apps: `git fetch origin main --tags --force`, then
     `git describe --tags --abbrev=0 --match '<prefix>*' origin/main` (the nearest release tag on
     main's history, which handles Room Charge's counter and same-day `-2` tags).
   - Approval apps: there is no tag. Ask the user to run `--unreleased` now (the Step 2 command;
     it only reads) and read prod's commit from its output.
5. `--after-tag` / `--after-run` jump to Step 3; `--after-deploy` jumps to Step 4.

## Step 1 - Pre-checks the tool does not do (all read-only)

Run the independent checks in parallel, then report them as one Step 1 table.

1. **Every PR merged since the last release, and its main run.** This covers the whole release,
   not only the newest merge.
   - List the merges:

         bash '<plugin>/scripts/merges.sh' '<app clone>' '<last release>' origin/main --pipeline-file '<pipeline yml>'

     One line per first-parent commit, oldest first: sha, PR number, `runs` (`yes`: its files
     start a main run; `no`: every file is under the trigger's path excludes, so no run starts, by
     design; `unknown`: the excludes could not be read), subject.
   - List the main runs: `pipelines_build`, action `list`, `definitions: [<PipelineId>]`,
     `branchName: "refs/heads/main"`, `queryOrder: "QueueTimeDescending"`, `top: 50`. The tool returns
     numbers: `status` 1 in progress, 2 completed, 32 not started; `result` 2 succeeded, 4
     partially succeeded, 8 failed, 32 canceled; `reason` 8 is a schedule. Ignore scheduled runs
     (PreArrival's nightly run deploys nothing). Match runs to merges
     by `sourceVersion`. A merge with no run of its own may be covered by a later run that includes
     it (Azure DevOps can batch); if you are unsure, use `get_changes` on the later run.
   - Report a table, one row per merge: PR, title, its run and that run's result, or "no run
     (excluded paths: <which>)". Then the verdict:
     - ✅ the newest commit that starts a run has a finished, succeeded run.
     - ⚠️ any merge whose own run failed, was canceled or partially succeeded, even when a later run
       is green: name it and what failed (`get_status` names the failing job; the log, via
       `pipelines_build_log`, says why). The user decides whether a later run settles it.
     - ⚠️ the newest run is still in progress or not started: wait for it.
     - ⚠️ a `runs: yes` merge with no run covering it: a run may still be queued; look again.
   - Whether a red DeployTest stops DeployProd depends on the app's pipeline (see "Source of
     truth"): on the App Service template it does not, so a red Test is the user's to explain
     before tagging; where DeployProd waits on DeployTest (PreArrival), it blocks the release.
2. **Test readiness: the user runs it.** Give the Handbook's readiness command ("Verify Test
   yourself") as a filled-in PowerShell command with `curl.exe`, the Test hostname from
   `Platform/Environments.md`, and the key left as `<test key>`. Never fetch or fill in the key.
   List the readiness checks the Handbook gives for this app, or say it gives none and that every
   registered check must be Healthy. Ask for the status code. On a `503`, the body names the failing
   check: say whether the Handbook covers it (ROC's `survey-hub` follows Pre Tour Survey: re-run,
   don't re-diagnose). Anything but `200` is ⚠️. Note any access restriction the Environments page
   gives for the app.
3. **Prod-config pre-flight since the last release.**

       bash '<plugin>/scripts/preflight.sh' '<app clone>' '<last release>' origin/main --pipeline-file '<pipeline yml>'

   It diffs the two trees, so it covers every merge in the range. For each line it prints, tell
   the user what to confirm:
   - a prod setting added or changed: its value under `prod:`
   - BAD or a new `$(variable)`: fix it before tagging, or the build fails
   - removed: delete it from the prod App Service by hand
   - UNREAD: check that entry by hand
   - a new config key: a prod value or a secret in the prod vault, which the user adds by hand
   - a new health check: confirm it passes in prod
   - WARNING (range): stop and recheck the last release
   - "nothing checked": say so as ❓, not ✅. Approval apps keep prod config in their deploy stage
     and variable groups, so tell the user to look there.
   Never list or read vault secrets yourself.
4. **Nothing about to move main.** In the app's clone:
   - `git ls-tree --name-only origin/main openspec/changes/`: a folder other than `archive` is an
     active OpenSpec change, whose archive PR will merge soon.
   - Active PRs into main: `repo_pull_request`, action `list`, `repositoryId: "<repository>"`,
     `project: "BGV Development"`, `targetRefName: "refs/heads/main"`, `status: "Active"`. Name
     each, and say which are archive PRs or set to auto-complete.
   If one may merge before the user tags, ReleaseNotesGenerator would release main as it is then:
   the user either waits for it or tags the commit they checked (Handbook, "Tag and push").

Then ask whether to continue. A ⚠️ is the user's call, not yours.

`<plugin>` is `${CLAUDE_PLUGIN_ROOT}`, with forward slashes. Only if that was not substituted, Glob
`*/scripts/merges.sh` under `~/.claude/plugins/cache/tzander-skills/release` (resolve `~` first);
if several copies match, ask which to use.

## Step 2 - Hand off to ReleaseNotesGenerator (the user runs it)

Give the commands from the Release-Notes-Generation page's "Release" section, one PowerShell block
each, run from the user's ReleaseNotesGenerator folder, with the app's path filled in:

1. `git pull` (updates the tool, not the app)
2. `dotnet run -- --unreleased`: read-only. Ask the user to paste this app's lines. **Compare its
   commit list with Step 1's merge table, PR by PR.** If it names a different last release (prod
   is behind the tag you used), say so, then rerun Step 1's merges.sh and preflight.sh from prod's
   release and report the difference before going on. List anything in one list and not the other.
3. `dotnet run -- <app clone> --dry-run`: previews the card and the release step. Check the tag it
   would push follows the Handbook's naming ("Tag and push"), or, for an Approval app, which run it
   would link.
4. `dotnet run -- <app clone> --teams`: posts the card with the user's webhook and pushes the tag
   (Approval apps: links the run to approve). That is why the user runs it.

Ask the user to tell you the tag, or the linked run's number, once it is done.

## Step 3 - After the tag (or the linked run): the run and the prod gate

1. **Find the release run.**
   - Tag apps: `pipelines_build` `list` with `branchName: "refs/tags/<tag>"`. The trigger lags a
     few minutes (the Handbook gives the measured lag). If none is there yet, say so and ask the
     user to tell you when to look again. **Never suggest queuing a run while the first may still
     be coming:** a second run doesn't replace the first, and both wait for approval. Only if none
     has appeared 10 minutes after the push, point to the Handbook's note on running one by hand
     with `refs/tags/<tag>`.
   - Approval apps: the run the tool linked (`pipelines_run` `get`).
2. **DeployTest.** Report the run's state and whether DeployTest went green, labelled as inferred
   unless the run has finished. Say what a red DeployTest means for this app (Step 1.1).
3. **Approve one run.** List this pipeline's runs that are still in progress for a release ref.
   Whether each is waiting on approval, waiting for the window, or still running is not visible
   to these tools: say so, and link the runs. Tell the user to approve only the newest, and to cancel
   the others before approving (the Handbook's "Exclusive lock" says which run deploys).
4. **When it deploys.** From the release window in the Handbook's production gates, work out when
   an approval given now deploys, in Mountain and UTC. Remind the user that a run already waiting
   for the window can't be pushed through, and point to the Handbook's advice on re-queueing.

## Step 4 - After the deploy: smoke and New Relic

1. **The deploy and its smoke.** Report the run's result. A green run with a failed stage, or the
   reverse, happens (the Handbook's Grand Central notes: "read the stage, not the badge"): name the
   failed job from `get_status`. Say which host the smoke checked (the App Service default host,
   or `customDomain` when the YAML sets one) and ask the user to open the vanity hostname
   themselves when the smoke didn't hit it.
2. **New Relic** (the account the Handbook's "Confirm telemetry arrived" names). The entity is the
   app's `newRelicAppName` from its YAML, or `app-<app>-p-26`. Get its GUID with `get_entity`,
   then query:

       SELECT * FROM Deployment WHERE entityGuid = '<guid>' SINCE '<deploy start, YYYY-MM-DD HH:MM:SS>' UNTIL now
       SELECT count(*) FROM Transaction WHERE entityGuid = '<guid>' SINCE '<deploy finish, YYYY-MM-DD HH:MM:SS>' TIMESERIES 15 minutes

   NRQL times are UTC. Expect one marker whose version is the release tag on Tag apps; on Approval
   apps say what version you found, without assuming one. A missing marker, or no transactions
   after the deploy, is ⚠️ even when the pipeline is green: both fail quietly. Early-morning deploys
   see little traffic: compare with the same hours a weekday before you call a low count a problem.
   If the New Relic tools are not connected, mark this ❓ and give the user the two queries.
3. **ROC:** remind the user of the Handbook's step that turns a ported page on. A deploy alone
   doesn't make it live.

**Next** after Step 4: the release is done when every row is ✅ or the user has accepted each ⚠️.
