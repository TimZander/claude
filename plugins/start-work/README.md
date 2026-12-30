# start-work

Bookend to `craft-pr`. Encodes the **Git Hygiene Before New Work**, **Branch Naming and PR Linking**, and **Mark Work Items Active** team procedures so every developer lands on the same starting line when picking up a card.

## Usage

```
/start-work 7212         # Azure DevOps origin: work item 7212 (github.com origin: asks GitHub or ADO)
/start-work #29          # github.com origin: GitHub issue 29 (Azure DevOps origin: work item 29)
/start-work              # detect next priority from "my work items" / assigned issues
```

The source follows the `origin` remote; on any other host, or with no `origin`, it asks.

Optional flags:

- `--base <branch>` — base the new branch on a non-`main` branch (e.g., a long-lived feature branch). Default: `main`.
- `--no-worktree` — skip worktree creation; create the branch in the current checkout instead. Default: a worktree is created at `.claude/worktrees/<id>-<slug>` for parallel multi-task isolation.

## What it does

1. **Detect source and fetch the card** — the source is decided from the `origin` remote's host (by the bundled `origin-info.sh`, which never prints the URL). On a github.com origin `#NN` is a GitHub issue and a bare ID asks; on an Azure DevOps origin both `NN` and `#NN` are work items. Any other host — GitHub Enterprise, a fork or mirror elsewhere — or no `origin` always asks. It fetches the title, description, state, assignee, and (ADO) area path and tags.
2. **Check the card before any branch exists** — for ADO, the state guard (by the state's category in the work-item type), the target state, your sign-in address, and whether the card is assigned to someone else are all settled here, so a "no" leaves nothing to clean up. For GitHub, a closed issue or one assigned to someone else asks first.
3. **Derive the slug** — kebab-case from the title, ≤ 50 chars.
4. **Run Git Hygiene and create the branch** — verify clean tree, fetch `origin/<base>`, and create `branches/<id>-<slug>` directly at the latest `origin/<base>` tip, so no fast-forward of local `<base>` is needed.
5. **Worktree by default** — branch lives in `.claude/worktrees/<id>-<slug>` for isolation. `--no-worktree` opts out.
6. **Mark work item active** — `gh issue edit --add-assignee @me` for GitHub, unless you are already assigned. For ADO it applies what step 2 settled: moves the card to `Active` (or the state you chose when the type has none) and assigns it to you, in one update guarded by the card's revision.
7. **Codebase research** — Explore subagent scoped to keywords from the card returns a short punch list of touched files.
8. **Draft plan handoff** — present the card + research + suggested approach for your review before any implementation begins. In a spec-driven repository, the inputs for the change's proposal instead (see below).

## In a spec-driven repository

When the base branch has `.claude/sdd-workflow.md` (installed by the [`sdd`](../sdd/README.md) plugin), start-work follows the sdd flow's starting line:

- **Start clean.** If the repository's default branch holds an active OpenSpec change (a folder in `openspec/changes/` other than `archive/`), start-work refuses to start from it before creating anything and points to `/sdd:archive-pr`. Naming the default branch with `--base` doesn't change that. From any other base the active changes are reported instead, since a branch off a feature branch may carry its change. A folder whose name breaks sdd's change-name rule is called out: `/sdd:archive-pr` can't archive it, so it is renamed or removed by hand. The default branch is what origin reports (`git ls-remote --symref origin HEAD`), else, only when origin can't be asked or names no branch, the clone's `origin/HEAD`, else `main`. A reported name that isn't a plain branch name (letters, digits, `.`, `_`, `/`, `-`, starting with a letter or digit) gives `main`, unless it is the `--base` you gave. Origin is asked with credential prompts off, SSH in batch mode unless you set your own ssh command or `ssh.variant`, and a 20-second limit where `timeout` works (not on stock macOS). When the default branch is a guess, a note says so and why, and the second step below leaves setup to you.
- **A ready checkout.** Once the branch exists, a second step runs the repository's own `scripts/sdd/setup.sh` (`session-start.sh` in a repository set up before sdd 0.5.2) in the new worktree (or the current checkout with `--no-worktree`), so a slow `npm ci` can't lose the new branch. It installs the pinned OpenSpec CLI and generates the `/opsx:*` commands, which are gitignored, so a new worktree would otherwise have neither. Only that script's `sdd:` status lines reach the handoff, as data, and a failure is a warning. start-work runs it without a permission prompt, so the script itself checks first that the checkout is exactly the default branch's tip with nothing changed or added, and that no folder above can change what runs (next bullet); anywhere else (a feature-branch base, local changes) it leaves setup to `/sdd:setup` (sdd 0.5.17 or later), which compares the files that decide what runs with the default branch's, or else to you, and says how. From sdd 0.5.0, nothing installs when Claude Code starts in a checkout: sdd's own SessionStart hook only reports, so in a checkout setup left to you, OpenSpec and `/opsx:*` stay missing until you run the setup. A repository not yet re-initialized with sdd 0.5.0 still carries the old repository hook, which runs the checkout's copy whenever Claude Code starts there, so read a feature branch before opening Claude Code in its checkout.
- **A check of the folders above.** The new worktree is inside the main checkout, which can have any branch checked out, and npm and version managers read files in the folders above the one they run in. So setup is also left to you, and not to `/sdd:setup`, which refuses the same (before sdd 0.5.19 it missed some of it), with a note naming each file, when:
  - any folder above has a `package.json` with `workspaces` (or one that can't be read, or is broken and has the word). npm may then use that folder's `package.json`, lock file and `.npmrc`, and empty its `node_modules`. Any list counts, so a repository whose own `package.json` has `workspaces` never gets the automatic setup in a nested worktree;
  - the checkout has no `package.json`, and a folder above has one, or a `node_modules`;
  - the main checkout, or a folder between it and the worktree, has a `package.json` that names a node or an npm (`packageManager`, `devEngines`, `engines`, `volta`) unless the worktree's own settles that, a committed `node_modules`, also in a submodule there, or a file of asdf, mise, proto, nodenv, nvm, Volta or Corepack (such as `.tool-versions`, `mise.toml`, `.nvmrc` or `.corepack.env`, which can name the registry npm itself is downloaded from) that isn't the default branch's or that may name other files (only plain versions, mise's tasks and a short list of settings are known not to; the note gives the line). The checkout's own ignored ones count too, such as `mise.local.toml`;
  - a folder above holds a repository that git can't read;
  - this can't be checked, for example because `node` doesn't start outside a project.

  Version managers' files above the repository are your own and don't count. That includes a repository around this one, whatever its branch. When setup is left to you, check out the up-to-date default branch in the checkout above and move away files of your own that git ignores, or use a worktree outside that folder, and run `start-work.sh --sdd-setup` again. What the note still names is the default branch's own, or a repository git can't read: read it, and decide whether to run the setup yourself. The check needs git 2.24 or later. Running the repository's setup script directly doesn't check anything. For `workspaces` that don't match the worktree that is harmless: `npm prefix`, run in the worktree, names the folder npm would use.
- **A proposal, not a plan.** The handoff gives the inputs for the change's proposal (scope and open questions) instead of an implementation plan, and the next step is `/opsx:propose`.

Of the sdd scripts, start-work calls only the ones the repository carries, so it doesn't need the `sdd` plugin installed to do this.

### Try it on a real repository

To check this flow against a spec-driven repository without touching it, its work items or its origin, run:

```bash
bash plugins/start-work/scripts/try-sdd-start.sh <path-to-a-checkout> [--base <branch>] [--keep]
```

It clones the checkout into a temporary directory, points the clone at the same origin (read-only), creates a branch and worktree there with `start-work.sh`, and runs `start-work.sh --sdd-setup` in it, so the real setup script and `npm ci` run. It ends with `RESULT=pass`, `RESULT=refused` (the default branch has an active change; the reason is shown), `RESULT=left` (setup was left to you because of files in the main checkout or above it, such as a `package.json` with `workspaces`) or `RESULT=fail`, and removes the temporary directory unless you pass `--keep`. On Windows, run it with Git Bash.

## Why a worktree by default

Worktrees keep new work isolated from the main checkout: uncommitted changes and untracked files in the parent stay put, switching contexts between tasks is one `cd` away, and there's no need to stash or juggle. The team standard documents `branches/<id>-<slug>` naming; the worktree just adds isolation on top of that — same branch name either way.

## Requirements

- `git` 2.31+ (worktree support and `rev-parse --path-format`)
- **GitHub:** `gh` CLI authenticated for the target repo
- **Spec-driven repositories:** Node.js 16 or later, which must also start outside a project (from `/`), and `npm`, which the repository's `scripts/sdd/setup.sh` uses to install the pinned OpenSpec CLI
- **ADO:** the consolidated Azure DevOps MCP server — the generation with `wit_work_item` and `wit_work_item_write`. No `az` CLI is needed. Reading the card is pre-approved; the state and assignee update goes through your permission settings and may prompt. Shell commands (including `gh issue edit` on the GitHub path) are still pre-approved; narrowing that is [#284](https://github.com/TimZander/claude/issues/284).
  - **On an older server** (per-operation tools such as `wit_get_work_item`), the ADO path stops and says the server needs updating. The GitHub path is unaffected.
