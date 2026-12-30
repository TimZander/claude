# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository

This is the **tzander-skills** Claude Code plugin marketplace (MIT License, Tim Zander). It provides a registry of plugins installable via `/plugin install plugin-name@tzander-skills`.

This repository doesn't use spec-driven development (sdd).

## Shared Team Standards

The shared `~/.claude/CLAUDE.md` (team coding standards) is sourced from `standards/CLAUDE.md` in this repo. When asked to add or edit shared/team rules, modify `standards/CLAUDE.md` — not the developer's `~/.claude/CLAUDE.md` directly.

That file loads in every session of every developer, so it holds only short rules that apply all the time. Put a rule a machine can check in a linter, hook or permission rule, and reference or procedure in a skill. Safety rules never live only in a skill, since a skill may not be installed or loaded. `scripts/test_standards-size.sh` fails when the file passes 6 KB; shorten or move something rather than raising the limit.

The shared `~/.claude/settings.json` (team permission rules and settings) is sourced from `standards/settings.json`. The sync scripts deep-merge team settings into the user's existing settings (arrays are unioned, objects are merged, personal entries are preserved — except an `allow` or `ask` entry with the exact text of a withdrawn team one, below). When asked to add or edit shared settings, modify `standards/settings.json`, and run `standards/validate-settings.py`: the team file may hold only `permissions.allow`/`ask`/`deny` and `attribution`, and the validator's docstring explains what each rule list may contain.

The team file's `allow` list is empty on purpose, and a test fails if it isn't. The team recommends auto mode, where a classifier judges each tool call and a matching `allow` rule would skip it; `ask` rules still prompt in auto mode, so the team file carries a few. Keep that list short: a rule that prompts on harmless commands teaches people to approve without reading, which protects less than the classifier. Add an `ask` rule only if it rarely fires and is nearly always right when it does. Adding an `allow` entry back is a policy change: it needs a reason it must bypass the classifier, and the validator still vets it.

The merge only ever adds. The one thing the sync takes away is an entry listed in `standards/withdrawn-allow.json`: every `allow` entry the team file has ever granted and every `ask` rule it has dropped, removed from the same list in the developer's settings on their next sync, by exact text (each removal is printed). So whenever an entry leaves the team `allow` or `ask` list, append it to the end of the matching list in that file and never delete, edit or reorder a line; `scripts/test_merge_settings.py` pins the existing entries and fails if an entry is in both files. The removal reaches a machine only when its developer re-runs setup, so for a grant that is dangerous to leave in place, also keep an `ask` rule that matches it (Claude Code checks `ask` before `allow`) and list it in `POLICY_ASK` in the validator. (The withdrawn `az` grants no longer have such a rule: one sync removes those grants and the `az` ask rules together.) The read-only allow list the team file carried until 2026-11 (git, gh and `az account` reads, ADO and New Relic MCP reads) is in the withdrawn file, and so are the `ask` rules withdrawn since: those for git read flags that write files, run programs or read outside the repo, which covered that list, and the `az` and `gh` host rules, which prompted too often. (The withdrawn push rules were reworded, or dropped because another rule covers them.) A command or skill whose `allowed-tools` grants bare `Bash` (the `BASELINE` in `scripts/check-allowed-tools.py`) lost those prompts too. A developer's own entry with the same text as a withdrawn one is removed too; to keep it, write it in another form, preferably an exact command (`Bash(git log --oneline -20)` for `Bash(git log:*)`), since a trailing `*` covers every flag. Current team `ask` rules cannot be opted out of personally — the next sync re-adds them.

### Where standards live

| Location | Scope | What belongs here |
|---|---|---|
| `standards/CLAUDE.md` | All repos, all developers | Short, always-applicable rules: coding conventions, tests, git and PR rules, safety |
| `standards/settings.json` | All repos, all developers | Permission rules (`ask`/`deny`; `allow` stays empty) and `attribution` only — the validator rejects `env`, `hooks` and every other key |
| `CLAUDE.md` (this file) | This repo only | Repo structure, plugin instructions, repo-specific references (e.g., SQL/TFVC for this project) |
| `~/.claude/CLAUDE.md` | All repos, one developer | Private credentials, connection strings, personal overrides (never edit directly — managed by sync scripts + personal additions) |

## Environment Setup

Run `./setup-env.sh` (bash) or `./setup-env.ps1` (PowerShell) to bootstrap the local environment:

1. **Git hooks** — Installs global hooks from `hooks/` to `~/.git-hooks/` (controlled by `hooks/hooks.json`). Sets `core.hooksPath` globally. Tests: `scripts/test_git-hooks.sh`. The hooks run on every commit and push, and starting a program is slow on Windows, so keep them in `/bin/sh` and start as few as possible.
2. **Team standards** — Syncs `standards/CLAUDE.md` into `~/.claude/CLAUDE.md` between the TEAM-STANDARDS markers, via `scripts/sync-standards.sh` / `scripts/Sync-TeamStandards.ps1` (tests: `scripts/test_sync-standards.sh`, `scripts/test-sync-teamstandards.ps1`). Content outside the markers is kept byte for byte; the previous file is copied to `~/.claude/CLAUDE.md.team-sync.bak` before an update. Damaged markers make this step change nothing and setup exit non-zero after the remaining steps. `standards/CLAUDE.md` must never contain the marker lines.
3. **Team settings** — Deep-merges `standards/settings.json` into `~/.claude/settings.json`, then removes the `allow` and `ask` entries listed in `standards/withdrawn-allow.json`, via `scripts/sync-settings.sh` (with `scripts/merge_settings.py`) / `scripts/Sync-TeamSettings.ps1` (with `scripts/Merge-JsonObjects.ps1` and `scripts/Remove-WithdrawnGrants.ps1`); tests: `scripts/test_sync-settings.sh`, `scripts/test_merge_settings.py`, `scripts/test-setup-env-integration.ps1`, `scripts/test-remove-withdrawngrants.ps1`, with list-file cases both loaders share in `scripts/fixtures/withdrawn-lists.json`. The previous file is copied to `~/.claude/settings.json.team-sync.bak` before an update, and removals are printed after the write. A missing or malformed withdrawn list never blocks the merge: the current team `ask` rules are still written, nothing is removed, and setup exits non-zero after the remaining steps, as it does when the merge itself fails.
4. **Azure DevOps CLI** — Sets `az devops configure --defaults organization=https://dev.azure.com/bgvone` when no default organization is set, via `scripts/set-az-default-org.sh` / `scripts/Set-AzDevOpsDefaultOrg.ps1` (tests: `scripts/test_set-az-default-org.sh`, `scripts/test-set-azdevopsdefaultorg.ps1`). A command that runs with `--detect false` and no `--org` uses this default and contacts no other host. No plugin in this repository relies on it any more: deep-review's story fetch (`resolve-pr.sh --fetch-story`, which runs `fetch-story.sh`) passes `--org` derived from origin inside the script; the developer's permission settings see only the `bash` call that runs the resolver. The default remains for a developer's own `az` commands. `--org` sends the credential to whatever host it names. Without `--org` and without `--detect false`, an azure-devops extension command (`az boards`, `az repos`, `az pipelines`, `az devops`, `az artifacts`) picks a host from the repo's git remotes and sends it the credential. No team rule prompts for either, so read Azure DevOps through the ADO MCP read tools instead. A default the developer already set is kept, even for another organization. A missing Azure CLI or extension, or a failing az call, is reported with az's own message and skipped; setup does not fail. `SETUP_ENV_AZ` swaps in a stub `az` for tests.

The script is idempotent — safe to re-run at any time.

### Per-repo hook opt-out

The `pre-push` hook blocks pushes to `main`/`master` globally. To opt out for a specific repo (e.g., personal projects), create a `.allow-push-main` file in that repo's root.

## Marketplace Structure

- `.claude-plugin/marketplace.json` — The marketplace registry. Lists all available plugins.
- `plugins/` — First-party plugin directories.
- `external_plugins/` — Community-submitted plugin directories.

## Example Values Must Be Generic

This repository is public. Examples in docs, commands, scripts, tests and comments are invented, never copied from a real employer's systems. That covers organization, project, repository, branch, server, database, schema and object names, source-control paths, people's names, work item titles and commit messages. A bare ticket, PR or changeset number gives nothing away and is fine.

Any obviously generic name is fine; prefer `contoso` in new examples: org `contoso`, projects `Contoso Development` / `Contoso Databases`, repo `ContosoCore`, database `ContosoCustom`, TFVC paths under `$/Contoso Databases/...`. In a command an agent might run as written, use `<ORG>`-style placeholders instead.

The one exception is the team's real default Azure DevOps organization, in the files that set or test it: `setup-env.sh`, `setup-env.ps1`, step 4 of Environment Setup above, `scripts/test_set-az-default-org.sh`, `scripts/test-set-azdevopsdefaultorg.ps1` and `standards/test-validate-settings.py`.

## Adding a New Plugin

1. Create a plugin directory under `plugins/` or `external_plugins/` with at least a `README.md`.
2. Add an entry to `.claude-plugin/marketplace.json` in the `plugins` array:
   ```json
   {
     "name": "plugin-name",
     "description": "What it does",
     "author": { "name": "Author Name" },
     "source": "./plugins/plugin-name",
     "category": "development"
   }
   ```
3. The `source` path must be relative to the repository root.
4. Keep `allowed-tools` narrow: CI (`scripts/check-allowed-tools.py`) rejects a new command, skill or agent that pre-approves bare `Bash`, a Bash rule that launches an interpreter or starts with `*`, or an unrestricted `WebFetch`.

## Plugin Logic: Prefer Scripts Over Inline Markdown

When a plugin command needs non-trivial logic (dependency resolution, multi-step conditionals, file manipulation beyond one command, error handling with specific remediation), put it in a concrete script under `plugins/<plugin>/scripts/` and invoke it from the command markdown. The agent should act as a **handler**: decide what script to call, pass arguments, and interpret the result — not re-execute the logic step-by-step.

Inline bash in markdown is re-interpreted by the agent on every run, can't be tested outside the agent, and tends to grow unboundedly as review cycles surface edge cases. A committed script is deterministic, shell-testable (`bash -n` for syntax, a smoke-test script for behavior), and copy-pastable between plugins.

Ship a minimal smoke test (even ~20 lines) alongside any script that encodes non-trivial logic — verify the usage error and the happy path at minimum. The first time the script is edited, the test pays for itself.

Add every new test file to `scripts/all-tests.txt`; `scripts/test_run-all-tests.sh` fails when one is missing. `bash scripts/run-all-tests.sh` runs them all. A CI step that runs under `shell: powershell` also goes in `$WindowsPowerShellTests` in `scripts/Invoke-TestsInWsl.ps1`; the same test checks that list against the workflows. On Windows, run `scripts/Invoke-TestsInWsl.ps1` instead: it runs the list in WSL (git 2.32 or later), because Git Bash's slow process starts make the suites take many times longer there.

## Releasing the sdd Plugin

Several sdd pull requests are often open at once, so none of them picks a version. CI (`test-sdd-release.yml`) fails one that changes `version` in `plugins/sdd/.claude-plugin/plugin.json` and isn't a release.

- **A pull request that changes the plugin** leaves the version alone and adds a note, `plugins/sdd/unreleased/<name>.md`: one or more list items that say what changes for someone who upgrades, in the style of the README's "Upgrading to" sections.
- **A release** is its own pull request. On a branch from an up-to-date `main`, run `node scripts/sdd-release.mjs prepare` (the next patch version, or give one). It sets the version, moves the notes into a new "Upgrading to" section of the README, and lists the commits since the last release. Edit that section, since the opening lines it writes assume that repositories must re-run `/sdd:init`.
- **Update repositories from the release commit**, the first on `main` with that version. Later commits can hold unreleased changes under the same number.

## Python Plugin Dependencies

Plugins with Python runtime dependencies should resolve them via a cascade: (1) check if the current system interpreter already satisfies the deps; (2) install via `uv pip install --python <PY> --system` if `uv` is available, retrying with `--break-system-packages` on failure; (3) fall back to a user-local disposable venv at `${TMPDIR:-/tmp}/<plugin-name>-venv-$(id -u)`, probing for the interpreter at `bin/python` (Unix) or `Scripts/python.exe` (Windows); (4) verify the imports before proceeding.

A reference implementation lives at [`plugins/typ-glyph/scripts/dependency-check.sh`](plugins/typ-glyph/scripts/dependency-check.sh). Plugin authors should copy it into their plugin and invoke it from their command markdown:

```bash
bash <script_path>/dependency-check.sh <plugin-name> "<import-expr>" <pkg>...
```

where `<script_path>` is the directory holding the plugin's scripts (i.e., `plugins/<plugin>/scripts/`).

The script writes `PLUGIN_PY=<path>` as its last stdout line on success. Since shell variables don't survive across separate Bash tool invocations, capture that path and substitute the literal value for `<PLUGIN_PY>` in every subsequent script-execution step.

Packages with native C extensions (`cairosvg` → libcairo, `lxml` → libxml2, `psycopg2` → libpq) depend on system libraries that `pip` cannot install; the verify step surfaces a remediation hint if that's the failure mode.

## SQL Database Reference

When doing SQL-related work, the database schema is stored in Azure DevOps TFVC.
Connection details (org, project, TFVC path) are defined in the developer's
private `~/.claude/CLAUDE.md`. Use `az devops invoke` to query it.

**Prerequisites:** Before running any commands below, verify the required tools are installed:
1. Run `az --version` to confirm Azure CLI is installed.
2. Run `az extension list -o table` and check that `azure-devops` appears. If missing, install it with `az extension add --name azure-devops`.
3. Run `az account show` to confirm you are logged in. If not, run `az login`.

**Commands (prefix with `MSYS_NO_PATHCONV=1` on Git Bash to avoid path mangling):**

List items:
```
az devops invoke --area tfvc --resource items \
  --route-parameters project="<PROJECT>" \
  --query-parameters 'scopePath=<TFVC_ROOT>/Tables' 'recursionLevel=OneLevel' \
  --org <ORG_URL> -o json
```

Read a file:
```
az devops invoke --area tfvc --resource items \
  --route-parameters project="<PROJECT>" \
  --query-parameters 'path=<TFVC_ROOT>/Tables/dbo.Example.sql' 'includeContent=true' \
  --org <ORG_URL> -o json
```

Replace `<PROJECT>`, `<TFVC_ROOT>`, and `<ORG_URL>` with values from your private `~/.claude/CLAUDE.md`.

## No Attribution

Never add `Co-Authored-By` trailers, "generated by" footers, or any other attribution metadata to commit messages, PR titles, PR descriptions, issue comments, or any other generated output.

## Git Push Safety

These rules apply to all plugin commands and manual operations:

- **Never push to `main` or `master`** — all changes must go through pull requests
- **Never force push** (`--force`, `-f`, `--force-with-lease`) to any branch

## Testing

1. Register: `/plugin marketplace add TimZander/claude`
2. Verify the marketplace appears in `/plugin` > Discover.
3. Install a plugin: `/plugin install plugin-name@tzander-skills`
4. Confirm the plugin's commands/skills are available.
