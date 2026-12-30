---
description: Set up or update spec-driven development (OpenSpec + the sdd flow) in the current repository
argument-hint: "[--openspec-version <x.y.z>] [--host github|azure-devops] [--no-ci] [--no-install] [--allow-older]"
allowed-tools: Bash, Read, Glob
---

Set up this repository for spec-driven development, or update the sdd files it already has.
The installer script does the work; you run it, then report.

1. **Locate the installer.** It is `${CLAUDE_PLUGIN_ROOT}/scripts/sdd-init.sh`. If that path
   still reads literally `${CLAUDE_PLUGIN_ROOT}` (the variable wasn't substituted) or the file
   doesn't exist, find it instead: Glob for `**/sdd/**/scripts/sdd-init.sh` under
   `~/.claude/plugins` (resolve `~` to an absolute path first), skip any candidate whose plugin
   folder (the parent of `scripts/`) contains a `.orphaned_at` marker, and take the first that
   remains. If none remains, tell the user to reinstall the plugin and stop.
2. Run `bash <installer> --repo . $ARGUMENTS`.
   Its last line is `sdd-init: done` (possibly with a warning count) or `sdd-init: failed`.
3. On failure, report the error line and stop. If it says the repository's sdd files are newer than
   this plugin's, the plugin needs updating: never add `--allow-older` unless the user asks for the
   older files.
4. On success, summarise what it added or updated, grouped as plugin files, repo files and
   settings, and name the host from its first line (`host: …, from …`): it decides which CI
   template was installed. If the host came from "the default" but the repository is on Azure
   DevOps (or the other way round), say so and offer to re-run with `--host`. For each
   `warning:` line, say what the repo has, what sdd expects, and what the owner should decide.
   In particular:
   - a CLAUDE.md that already describes an OpenSpec workflow: point out the passages that
     `.claude/sdd-workflow.md` now covers, and offer to remove them (don't edit unasked);
   - `removed scripts.prepare`: not a warning, but name it: before 0.5.1 a plain `npm install`
     ran OpenSpec through it. A `prepare` warning means the repository's own value still runs
     `setup-agent-skills.mjs`; the owner decides whether to drop that part;
   - `… gives OpenSpec cross-spawn …`: the lock (or shrinkwrap) predates the `cross-spawn`
     override, and `npm ci` refuses it; the owner regenerates it with
     `npm install --package-lock-only --ignore-scripts` and commits it in the same PR. The same
     for a lock it `cannot read` or one that is lockfileVersion 1;
   - a different `overrides["@fission-ai/openspec"]["cross-spawn"]`, or an `overrides` or
     `engines` that is not an object: kept; say 7.0.6 to 7.1.0 have Windows command- and
     argument-injection advisories fixed in 7.1.1, and what sdd could not add;
   - `skipped OpenSpec's skill setup`: not a warning, but name it: the skills and `/opsx:*`
     commands are not generated until it runs where `CI` and `TF_BUILD` are unset;
   - a git older than 2.30: every sdd check fails until git is updated;
   - a different `engines.node`: kept; say sdd needs `^22.13.0 || >=23.5.0`, and that its scripts refuse Node 20 on Windows;
   - a different pinned OpenSpec version: kept as is. If the
     repo pins an OpenSpec older than 1.14.1, pass on the warning that 1.14.1's strict validation
     fails requirement text over 500 characters: the owner should split long requirements, on
     the old version, before bumping it in its own PR;
   - an active change without `base-pins.json`: `check-specs` fails until it is pinned. Pin it
     with `npm run spec:pin -- <name>` only after checking its deltas still hold the main spec's
     current text of every requirement they modify (pinning blesses that text);
   - invalid `sdd` settings in `package.json`: quote the message; the scripts fail until fixed;
   - no `package-lock.json`: CI's `npm ci` needs one, so create it with
     `npm install --package-lock-only --ignore-scripts` (it installs nothing and runs no scripts)
     and commit it.
   - `removed the sdd opt-out from CLAUDE.md`: not a warning, but name it, since the repository
     had opted out of sdd before.
   - `removed hooks.SessionStart (scripts/sdd/session-start.sh)`: not a warning, but name it: the
     hook sdd added before 0.5.0 ran the checkout's own script (an `npm ci` and OpenSpec) at
     every session start, including in checkouts of unreviewed branches. The plugin's own hook
     only reports now; `/sdd:setup` or a person installs (below).
   - `updated scripts.…` in `package.json`: not a warning, but name it, since it changed a value
     already in the repository, and only one sdd wrote itself: `openspec` and `spec:validate` from
     before 0.4.7 now run through `scripts/sdd/bash.mjs`, so they work from cmd.exe on Windows,
     and `spec:check` from before 0.5.5 now runs `scripts/sdd/check-specs.mjs` with no bash;
   - `updated engines.node …`: not a warning, but name it: sdd dropped Node 20, and the field
     describes the whole repository. Tell the owner to check which Node.js their CI, their hosting
     and any `engine-strict` setting use before merging;
   - Node.js `is outside the range sdd supports`: the setup went on, but the owner should update
     Node.js here;
   - a different `openspec`, `spec:validate` or `spec:check` script: kept as is, but say that a
     value calling `bash` directly fails from cmd.exe (how npm runs scripts on Windows) or runs
     WSL's bash, so the owner may want sdd's value, which the warning gives.
   - the other host's `sdd-checks` file: it no longer runs; offer to delete it in the same PR.
   - `removed scripts/sdd/session-start.sh (renamed scripts/sdd/setup.sh)` or `removed
     scripts/sdd/sdd-github.mjs (GitHub only)`: not a warning, but name it; anything of the
     repository's own that ran the old file should run the new one, or nothing.
   - `scripts/sdd/<file> is not sdd's, so it was kept`: the repository has its own file where sdd
     retired one; say so, and leave it.
5. List the next steps that apply:
   - commit the changes on a branch and open a PR (this is a code-free change);
   - restart Claude Code here so the `/opsx:*` commands `/sdd:init` generated load;
   - in every other checkout of the repository, `/sdd:setup` installs the pinned OpenSpec CLI, when
     the files that decide what runs are the default branch's (so only once this PR has merged).
     Otherwise installing is a person's decision, once they have read the branch's `package.json`, `package-lock.json`,
     `scripts/sdd/` and any `.npmrc`: `npm ci --ignore-scripts --include=dev`, then
     `node scripts/sdd/setup-agent-skills.mjs`. Nothing installs at session start;
   - `openspec/specs/` is empty: describe the first capability with `/opsx:propose`;
   - on GitHub: the `sdd-checks` workflow uses `pull_request_target`, so it runs from the
     default branch only after this PR merges; to gate merging, require its `checks` job in
     branch protection (or, with `"sdd": { "statuses": true }`, the `sdd/<check>` statuses one
     by one). Tell the owner once, too, that in a public repository GitHub's default policy
     blocks `pull_request_target`, so every `sdd-checks` run ends in `startup_failure` with no
     jobs until the owner allows that event in the repository's **Settings → Actions →
     Policies** (https://gh.io/securely-using-pull_request_target#default-policy-for-pull_request_target);
     private and internal repositories aren't affected. Never offer to switch the workflow to
     `pull_request` instead: that lets a PR edit its own judge;
   - on Azure DevOps: create a pipeline from `.azure-pipelines/sdd-checks.yml` and add it to the
     default branch's Build Validation policy (Azure Repos ignores YAML PR triggers), and set a
     pipeline variable `SDD_DEFAULT_BRANCH` if the default branch isn't `main`. Say plainly
     that its verdicts are advisory: a PR build runs the PR's own YAML and scripts. A repository
     that already runs `check-specs.sh` in its own pipeline can keep that or switch to this one.
     With a "Minimum number of reviewers" policy, every archive PR waits for one approval unless
     the owner sets `"archiveBypassReviewers": true` (which needs the bypass permission); ask;
   - a repository with its own copies of what sdd now does (pin scripts, a requirements check, a
     main-spec diff, its own archive check): offer to retire them, one PR each, after this one
     merges and the new checks have run on a PR.
