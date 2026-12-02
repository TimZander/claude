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

- `--base <branch>` — base the new branch on another branch (e.g., a long-lived feature branch). Default: origin's default branch, or `main` when origin doesn't say.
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

- **Start clean.** If origin's default branch (as origin reports it, not a clone's possibly stale `origin/HEAD`) holds an active OpenSpec change (a folder in `openspec/changes/` other than `archive/`), start-work refuses to start from it before creating anything and points to `/sdd:archive-pr`. Naming the default branch with `--base` doesn't change that. From any other base the active changes are reported instead, since a branch off a feature branch may carry its change. A folder whose name breaks sdd's change-name rule is called out: `/sdd:archive-pr` can't archive it, so it is renamed or removed by hand.
- **A ready checkout.** Once the branch exists, start-work runs the repository's own `scripts/sdd/session-start.sh` in the new worktree (or the current checkout with `--no-worktree`), as a separate step so a slow `npm ci` can't lose the new branch. It installs the pinned OpenSpec CLI and generates the `/opsx:*` commands, which are gitignored, so a new worktree would otherwise have neither. Only that script's `sdd:` status lines reach the handoff, as data, and a failure is reported as a warning. start-work runs it only when the base is origin's default branch, and only the committed copy: start-work runs without a permission prompt, and another branch's copy may be code nobody has read. From another base, or when origin doesn't say which branch is its default, it tells you how to run it yourself. Note that the repository's own SessionStart hook (which sdd installs) runs the checkout's copy whenever Claude Code starts there, so read a feature branch before opening Claude Code in its worktree.
- **A proposal, not a plan.** The handoff gives the inputs for the change's proposal (scope and open questions) instead of an implementation plan, and the next step is `/opsx:propose`.

start-work calls only scripts the repository carries, so it doesn't need the `sdd` plugin installed to do this.

## Why a worktree by default

Worktrees keep new work isolated from the main checkout: uncommitted changes and untracked files in the parent stay put, switching contexts between tasks is one `cd` away, and there's no need to stash or juggle. The team standard documents `branches/<id>-<slug>` naming; the worktree just adds isolation on top of that — same branch name either way.

## Requirements

- `git` 2.31+ (worktree support and `rev-parse --path-format`)
- **GitHub:** `gh` CLI authenticated for the target repo
- **Spec-driven repositories:** Node.js and `npm`, which the repository's `session-start.sh` uses to install the pinned OpenSpec CLI
- **ADO:** the consolidated Azure DevOps MCP server — the generation with `wit_work_item` and `wit_work_item_write`. No `az` CLI is needed. Reading the card is pre-approved; the state and assignee update goes through your permission settings and may prompt. Shell commands (including `gh issue edit` on the GitHub path) are still pre-approved; narrowing that is [#284](https://github.com/TimZander/claude/issues/284).
  - **On an older server** (per-operation tools such as `wit_get_work_item`), the ADO path stops and says the server needs updating. The GitHub path is unaffected.
