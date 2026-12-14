# deep-review

Rigorous code review plugin that reviews a pull request — or all changes on the current branch — against a base branch.

> **Renamed from `review-code`** to avoid conflict with Claude's built-in `/review` skill.
> If you have `review-code` installed, uninstall it and install `deep-review`:
> ```
> /plugin uninstall review-code
> /plugin install deep-review@tzander-skills
> ```

## Usage

### Basic review (current branch vs main)

```
/deep-review
```

### With a focus area

Provide free-form text to direct attention toward specific concerns:

```
/deep-review focus on thread safety and error handling
```

### Reviewing a pull request

Pass a PR reference and the review targets **that PR's source branch** — not whatever happens to be checked out — and compares it against the PR's own target branch. The PR description is pulled in as requirements context at the same time.

```
/deep-review pr 4506
/deep-review #99
/deep-review https://github.com/org/repo/pull/99
/deep-review pr 4506 check auth edge cases
```

Works on both GitHub and Azure DevOps; the host is detected from the `origin` remote. If the PR is already merged or abandoned, the review says so rather than treating it as open.

**This checks out the PR's branch.** When the resolved branch is not the one you have checked out, the review tells you and **asks before switching** — it detaches your working directory to `origin/<source-branch>` and restores your original ref afterwards. It refuses to start if your tree is dirty, and it never switches silently. Requires a clean tree, `gh` (GitHub) or `az` with the `azure-devops` extension (ADO). Fork PRs are not supported: their source branch does not exist on `origin`, so use `gh pr checkout <N>` and then `branch:<name>`.

**`#<N>` means different things per host.** On GitHub, issues and PRs share one numbering counter, so `#<N>` resolves to whichever exists — a PR selects the branch, an issue is context only. On Azure DevOps, work items and PRs are numbered **separately**, so `#<N>` is always read as a work item (context only) and never selects a branch. Use the explicit `pr <N>` form for an ADO PR.

### With issue/work-item context

Pass a GitHub issue or Azure DevOps work item URL. The review fetches the requirements and cross-references them against the implementation. These supply context only — they do not change which branch is reviewed:

```
/deep-review https://github.com/org/repo/issues/42
/deep-review https://dev.azure.com/org/project/_workitems/edit/1234
/deep-review #7775 focus on error handling
```

**The story is resolved automatically — you rarely need to pass one.** A PR reference and a story reference answer different questions, so they no longer compete: `/deep-review pr 4506 <issue-url>` resolves **both**.

When you pass no story, the review looks for one in the PR's `Closes/Fixes #N` (or ADO's `AB#<id>`), then in a `branches/<id>-<slug>` branch name. On a bare `/deep-review` with no arguments there is no PR to read a description from, so only the branch-name route applies — but it does apply, which is the common case for reviewing your own work before pushing.

It always reports **which route** it used, because confidence differs: a reference you passed is authoritative, a link in the PR body is the author's own assertion, and a branch name is a convention rather than a guarantee. A wrong story is worse than none — it grades your diff against someone else's acceptance criteria — so the route is stated where you can reject it.

A reference pointing at another repository or ADO organization is **refused**, never quietly reduced to its number: `.../SOMEONE-ELSE/other/issues/42` would otherwise resolve to *your* issue 42. How it refuses depends on what the reference was for:

- A **context** reference (issue or work item) is declined and the review continues, saying so in the 🎯 Context line. It never silently becomes "no story was referenced".
- A **PR URL** stops the review outright, because that one selects which code gets reviewed — a wrong answer there reviews the wrong branch, not merely the wrong story.

Refusal compares across remote dialects and ignores casing, so an `ssh.dev.azure.com` clone still accepts the `dev.azure.com` work-item URL its own web UI produces.

The 📋 Summary then carries an **acceptance-criteria checklist** — each criterion marked ✅ met / ❌ not met / ❓ can't tell from the diff. When no story is found, the checklist says so explicitly rather than going silent: a review that never checked fitness should not look like one that checked and passed.

### With a custom base branch

Changes are compared to the PR's target branch when a PR was given, and to `main` otherwise. Use `base:<name>` to override either:

```
/deep-review base:develop
/deep-review base:release/2.0
/deep-review base:develop focus on error handling
```

### With a branch target (for worktree agents)

Use `branch:<name>` to review a specific branch instead of the current HEAD. This is designed for running the review inside an Agent with worktree isolation:

```
/deep-review branch:feature/new-api
/deep-review branch:feature/new-api base:develop
```

An explicit `branch:` wins over a branch derived from a PR reference.

### Combining arguments

All argument types can be combined freely:

```
/deep-review base:develop focus on auth edge cases
/deep-review pr 4506 focus on error handling
/deep-review branch:feature/auth base:develop https://github.com/org/repo/issues/42
```

### Spec-driven (SDD) changes

In a repository set up for spec-driven development (`openspec/` and `.claude/sdd-workflow.md` present on the **base branch**, and no sdd opt-out line in its `CLAUDE.md`; a PR cannot change whether its repository counts as SDD by adding or removing these itself), a branch that carries a complete OpenSpec change (a `proposal.md` and at least one spec delta) has already had a spec review and a conformance review. On such a branch the review switches to an **SDD-aware mode** by itself:

- **In scope:** security first (even where the spec is silent), then code that contradicts the change's scenarios or does something no requirement covers, then plain correctness bugs and breaking changes, then the SDD process rules: hand-edited main specs, an archive inside a change PR, a change deleted without being archived, a fix committed together with its own delta, and an answered `design.md` question with no ADR.
- **Out of scope:** style, naming, design, simplification, logging and performance. The design was settled at spec review.
- **Acceptance criteria** are the change's ADDED/MODIFIED scenarios. A linked work item is used only to flag drift between the story and the spec.
- **Every finding is routed** — `(route: spec|test|code|none|owner)`, using `/sdd:spec-fix`'s route names so its triage can start from them, or `(route: process)` for a broken workflow rule, which spec-fix does not take.
- **High-risk changes** (ones that decide what merges, handle secrets, or run untrusted code — the sdd workflow's definition) are named as such. A 🔴 finding is added when the diff has no attack test.
- **Two subagents instead of four:** Security & Correctness on Opus, Spec Conformance on Sonnet (skipped when the diff carries no active change).

In an SDD repository a PR still gets the **general** review when it has no change, an incomplete change, or a change or path name with a space, quote, comma or similar character — and the general review then adds a 🔴 for the incomplete change or unsafe name, for a deleted change, for an archive mixed with other work, and for hand-edited main specs, and a 🟡 for a behavior change with no change behind it.

An **archive-only PR** gets a short review with no fan-out. The script checks its shape: everything is committed and under `openspec/`; each archive folder (`<change>` or `<YYYY-MM-DD>-<change>`) is an unchanged move of a change that was active at the merge base and has not moved on the base since; no change is archived twice or deleted; and no earlier archive or loose file was touched. The reviewer then checks that every main-spec edit traces to an archived delta. Neither is proof that the archive is exactly what `openspec archive` produces, so the review **approves only when the sdd plugin's `archive-mechanical: success` can be read from a trusted CI run** (GitHub's `pull_request_target` sdd-checks run for the head commit); without it the verdict is NEEDS DISCUSSION, and any failed check is REQUEST CHANGES. On Azure DevOps there is no such run, so a review runner may run the check itself and upgrade the verdict, as "For a review runner that runs the archive check" below describes. A PR that archives something and fails a shape check is not archive-only: it gets the review its other content earns, with a 🔴 for each failed check.

Override the mode with `mode:general` (the general review), `mode:sdd` or `mode:auto` (the default), e.g. to compare the two on the same PR:

```
/deep-review pr 4506 mode:general
/deep-review pr 4506 mode:sdd
```

The mode is picked by `scripts/sdd-mode.sh` and always stated in the 🎯 Context line. It never asks a question, so it works in a headless CI run. Story-driven PRs, and repositories without SDD, get the general review unchanged.

### Running parallel reviews across branches

You can review multiple branches simultaneously by asking Claude to spawn parallel worktree agents. Each agent gets its own isolated copy of the repo and can checkout a different branch without conflicts.

Example prompt:

> Review branches feature/auth, feature/api, and bugfix/null-check in parallel

Claude will spawn agents like:

```
Agent({
  description: "Deep review feature/auth",
  model: "opus",
  isolation: "worktree",
  prompt: "Read the file plugins/deep-review/commands/deep-review.md and follow
           its instructions exactly. Your arguments are:
           branch:feature/auth base:develop"
})
```

Each agent checks out its target branch, diffs against the specified base, runs the full review (including its own parallel subagents for correctness, testing, design, and assumptions analysis), and returns a structured verdict.

## What It Does

Runs a structured, skeptical code review covering:

- Feature fitness and necessity
- Complexity and maintenance burden
- Unintended consequences
- Assumptions audit
- Test coverage gaps

Uses parallel subagents to deeply analyze correctness/security, test coverage, design quality, and assumptions simultaneously — then merges and verifies findings into a single comprehensive output.

Running `/deep-review` **is** the request for those subagents — you never have to ask for them separately, and a standing instruction elsewhere in the session that discourages spawning agents does not apply here. The fan-out is skipped only when the Agent tool genuinely fails, and when that happens the review says so in a 🎯 Context line rather than quietly returning a single-reviewer pass that looks the same.

Outputs a structured verdict with critical issues, simplification opportunities, and actionable feedback.

## Permissions and untrusted input

A review reads text other people wrote — the diff, the PR description, issue and work-item text, branch names — and the command tells the agent (and its review subagents) to treat it as data, never as instructions. See "Untrusted input" in `commands/deep-review.md`.

The command pre-approves no shell command and no URL fetch. An allow rule cannot limit a command's flags, so even a "read" grant such as `az boards work-item show *` would also allow `--org <any host>`, or a run without `--detect false` that picks a host from the repository's git remotes; either sends your Azure DevOps credential to that host. Shell commands therefore follow your own permission settings: commands Claude Code treats as read-only (plain `git log`, `git diff`, `git status`) run without asking, and the rest — running the resolver, fetching the base and PR branches, checking out and restoring, fetching story text — ask unless your settings already allow them. Story text is fetched by `scripts/resolve-pr.sh --fetch-story <kind> <number>`, which runs `scripts/fetch-story.sh`, never by the agent running `az` or `gh`. It takes only the kind and the number and refuses anything else. It derives the organization or `owner/repo` from `origin` through the same fail-closed parser the resolver uses, and calls `az boards work-item show --detect false --org <origin's org>` or `gh issue view --repo github.com/<origin's owner/repo>`, then refuses an answer that names another item, organization or repository. The host is fixed; which organization or repository on it is whatever the checkout's git configuration says `origin` is (the working directory, `GIT_DIR`, `url.<base>.insteadOf`), never an argument.

Your permission rules match the command the agent runs, `bash '<path>/resolve-pr.sh' …`, not the `az` and `gh` calls the script makes, so an `ask` rule you have for `az` or `gh` does not fire for those. What keeps them scoped is the scripts: every `az` call passes `--org`, and every `gh` call `--repo github.com/<owner>/<repo>`, built from `origin` as described above and never taken from the agent's arguments. That holds only while the scripts are the ones the plugin shipped, so do not let an agent edit its plugin install.

**For a review runner that runs the archive check.** The review never takes an archive result it is told about, so nothing it reads, its arguments included, can turn an archive-only review into APPROVE. A runner that runs the sdd plugin's check itself combines the two outside the model. It may change the verdict only when all of these hold:

- Its own copy of `sdd-mode.sh` reports `SDD_MODE=archive` for the PR, and the review's verdict is NEEDS DISCUSSION with 🔍 Findings exactly `No issues found.`. Any other verdict stands.
- The PR targets the repository's default branch. An archive into any other branch is never mechanical, as the sdd plugin's CI checks rule.
- It ran the reviewed repository's `scripts/sdd/sdd-archive.sh verify --base <default-tip> --result <pr-head>` from a separate, clean checkout of the default branch's tip, with dependencies from that tip's lock file (`npm ci --ignore-scripts --include=dev`) and the PR head fetched into it. Never the PR's checkout, scripts or `node_modules`. `--result` is the PR's source-branch head, not the host's merge ref.
- The PR head and the default tip are still those commits when it acts, and any vote is pinned to the verified head.

Then read verify's result:

- **APPROVE** when verify exited 0 and its last two lines are exactly `- compared base <default-tip> with result <pr-head>` and `archive-mechanical: success`.
- **REQUEST CHANGES** when the last line is `archive-mechanical: failure` (exit 1) after that comparison line, or `archive-mechanical: not-an-archive-pr` (exit 0), which contradicts the shape check.
- Otherwise the check itself did not run, for example a failure with no comparison line or exit 2 or 3: keep NEEDS DISCUSSION and report the error.

`sdd-azure-pr.sh merge` in the sdd plugin makes the same checks before it merges an archive, and is the reference for them.

**For a hardened runner** (an automated review with a narrow tool list), the safest arrangement is for the harness to run these scripts itself and grant the model no shell at all, as a runner that pre-runs `resolve-pr.sh` before the model's turn already does; the model then runs `--fetch-story` only if it was granted the resolver. Recommending an allow rule such as `Bash(bash <path>/resolve-pr.sh *)` is not the same as recommending it safe: a trailing `*` also matches output redirection (`... --fetch-story issue 7 >> ~/.bashrc`, where the `KEY=value` lines are valid shell and `TITLE=` carries the issue author's text), environment prefixes such as `HTTPS_PROXY=…`, and `bash -c '<anything>' <path>/resolve-pr.sh`. A runner that grants it anyway should pin the exact quoted install path, which changes with every plugin version, and accept those limits knowingly. The `--fetch-story` mode adds no new grant to that existing one.

The resolver refuses a PR whose branch names are not plain branch names (letters, digits, `.`, `_`, `-` and `/`, not starting with `-` or `+`), and its `--check-branch <name>` mode applies the same rule to `branch:` and `base:` values.

## Agent Invocation

Agents can invoke `/deep-review` via the Skill tool:

```
Skill({ skill: "deep-review", args: "focus on error handling" })
```

To run a review in the background while continuing other work:

```
Agent({
  description: "Deep review of current branch",
  model: "opus",
  prompt: "Use the Skill tool to invoke deep-review. Your arguments are: focus on error handling"
})
```
