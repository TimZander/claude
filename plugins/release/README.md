# release

`/release` walks a developer through releasing one of BGV's E41 apps: ROC, STC, Pre Tour Survey,
Room Charge, Grand Central and PreArrival (not Medallion, which uses classic Releases). It runs the
read-only checks that ReleaseNotesGenerator doesn't, over every PR merged since the last release.
Then it hands off to that tool, follows the run to production and checks New Relic.

The Handbook owns the process: `Development-Workflow/Releasing-Applications.md`, its child page
`Release-Notes-Generation.md`, and `Platform/Environments.md`. The command reads them on every run
and follows them when they disagree with it. Per-app facts (path excludes, whether production waits
for Test, the New Relic name) come from each app's own pipeline YAML. Either can change without this
plugin going stale.

## Install

```
/plugin install release@tzander-skills
```

## Usage

```
/release                                        # the app is found from the current repository
/release stc                                    # or named
/release --after-tag stc-release-2026.12.10     # resume once the tag is pushed (tag apps)
/release gc --after-run 28900                   # resume on the run ReleaseNotesGenerator linked (GC, PreArrival)
/release --after-deploy stc-release-2026.12.10  # resume after the deploy
```

0. **Which app and the last release**: what prod has. ReleaseNotesGenerator's `--unreleased` is
   the authority. For tag apps the skill starts from the nearest release tag and confirms it in
   step 2.
1. **Pre-checks** (read-only), each reported as one table row (✅ / ⚠️ / 👤 yours / ❓ could not
   check):
   - every PR merged since the last release, with its own `main` run and result. A failed run is
     flagged even when a later run is green. Merges that touch only excluded paths start no run;
   - Test readiness, as a PowerShell command for **you** to run;
   - the prod-config pre-flight;
   - open OpenSpec changes and active PRs that would move `main`.
2. **Hand-off** to ReleaseNotesGenerator: `--unreleased` (compared PR by PR with step 1),
   `--dry-run`, then `--teams`. **You** run them.
3. **After the tag or linked run:**
   - confirms the run started, and never suggests a second one while the first may be coming;
   - reports DeployTest and which run to approve;
   - says when the Handbook's release window deploys it, in Mountain and UTC.
4. **After the deploy**: the smoke, the New Relic deployment marker and transactions.

## What it never does

It never pushes a tag, posts to Teams, or queues, approves or cancels a run. It never reads a secret
(health keys, the Teams webhook, vault values, appsettings values). Those are yours.

`allowed-tools` pre-approves only reads: Read/Grep/Glob, AskUserQuestion, ToolSearch (to load the
MCP tools), the Azure DevOps pipeline and PR read tools, and two New Relic read tools. Shell
commands (`git fetch`, the scripts) go through your permission mode.

The Azure DevOps tools can't see stage-by-stage results, Environment approvals or the release
window's check. The command says so where it would need them, and asks you to look at the run page.

## Requirements

- The Azure DevOps MCP server (org `bgvone`, project `BGV Development`). The New Relic MCP server
  is needed for step 4; without it, the command gives you the queries.
- Local clones of the app's repository and `ReleaseNotesGenerator` (set up as its Handbook page
  says), and ideally of `handbook`.

## Scripts

Both are read-only (git only) and print candidates for a person to check, not verdicts.

- `scripts/merges.sh <repo> <last release> [<to-ref>] [--pipeline-file <path>]`: every
  first-parent commit in the range, oldest first. Each line has its PR number, whether its files
  start a run under the pipeline's `trigger: paths: exclude`, and its subject.
- `scripts/preflight.sh <repo> <last release> [<to-ref>] [--pipeline-file <path>]`: a tree diff
  over the whole range. It reports:
  - prod settings under `prod:` → `settings:`: added, removed, changed, empty or `<TODO>`, a new
    `$(variable)`, or an entry it can't parse;
  - other `prod:` parameters;
  - config keys added to `appsettings*.json` (keys, never values) or read in new `*.cs` lines;
  - health-check registrations added or removed (moves are ignored).

  It skips test projects. With no `prod:` block (Grand Central, PreArrival), it says nothing was
  checked rather than "none".

  **Known blind spots:** a new property on an options class already bound with `GetSection` or
  `Configure<T>`, multi-line health-check registrations, and `AddCheck(...)` on something that
  isn't a health check.

```
bash plugins/release/scripts/test_merges.sh
bash plugins/release/scripts/test_preflight.sh
```
