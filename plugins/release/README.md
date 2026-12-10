# release

`/release` walks a developer through releasing one of BGV's E41 apps: ROC, STC, Pre Tour Survey,
Room Charge, Grand Central and PreArrival. It runs the read-only checks that ReleaseNotesGenerator
doesn't do, hands off to that tool, then follows the run to production and checks New Relic.

The Handbook owns the process: `Development-Workflow/Releasing-Applications.md` and its child page
`Release-Notes-Generation.md`. The command reads both on every run and follows them when they
disagree with it, so the pages can change without this plugin going stale.

## Install

```
/plugin install release@tzander-skills
```

## Usage

```
/release            # the app is found from the current repository
/release stc        # or named
/release --after-tag stc-release-2026.12.10      # resume once the tag is pushed
/release --after-deploy stc-release-2026.12.10   # resume after the early-morning deploy
```

1. **Pre-checks** (read-only): the latest `main` run is green, or no run started since the last
   merge (it says which merges and why); the Test readiness command for **you** to run; the
   prod-config pre-flight since the last release tag; open OpenSpec changes and active PRs that
   would move `main`'s tip.
2. **Hand-off** to ReleaseNotesGenerator: `--unreleased`, `--dry-run`, then `--teams`, which
   **you** run.
3. **After the tag**: confirms a run started (the trigger lags 2-3 minutes; it never suggests a
   second run), DeployTest's result, which waiting run to approve, and when the 01:00-06:00
   Mountain window deploys it.
4. **After the deploy**: the smoke, the New Relic deployment marker and transactions (account
   3356357).

## What it never does

Push a tag, post to Teams, queue, approve or cancel a run, or read a secret (health keys, the Teams
webhook, vault values). Those are yours. `allowed-tools` pre-approves only reads: Read/Grep/Glob,
the Azure DevOps pipeline and PR read tools, and two New Relic read tools. Every shell command
(the `git fetch`, the pre-flight script) asks first.

## Requirements

- The Azure DevOps MCP server (org `bgvone`, project `BGV Development`), and the New Relic MCP
  server for step 4 (without it, the command gives you the queries).
- A local clone of the app's repository, of `ReleaseNotesGenerator` (set up as its Handbook page
  says) and, ideally, of `handbook`.

## Pre-flight script

`scripts/preflight.sh <repo> <last-release-tag> [<to-ref>] [--pipeline-file <path>]` compares the
two refs and prints three sections: prod settings under `prod:` → `settings:` in the pipeline YAML
(added, removed, changed, empty or `<TODO>`, new `$(variables)`), config keys added to
`appsettings*.json` or read in new `*.cs` lines, and health-check registrations added or removed.
Test projects are skipped. Its output is a list to check, not a verdict.

```
bash plugins/release/scripts/test_preflight.sh
```
