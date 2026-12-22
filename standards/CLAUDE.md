# Team Coding Standards

These standards are automatically synced into each developer's `~/.claude/CLAUDE.md`
via the sync scripts at the repository root. Team settings (`standards/settings.json`)
are also synced into `~/.claude/settings.json`. Edit these files to update the team's
standards, then have each developer re-run the sync script.

## Naming Conventions

- Use `x` as the variable name for simple lambda expressions
- Only one type per file, except DTO classes may remain in the same file as their associated non-DTO class

## Formatting and Style

- Always use curly braces for `if` statements, even for single-line bodies
- Prioritize code readability and maintainability

## Patterns to Prefer

- Use `is null` instead of `== null`
- Prefer `using` statements over fully qualified type names

## Patterns to Avoid

- Do not use type aliases unless absolutely necessary

## Language-Specific Rules

### C#

- Always use explicit types instead of `var` unless the type is immediately obvious from the right side of the assignment
- Use `string.Empty` instead of `""`
- Prefix private fields with `_` and use camelCase (e.g., `_connectionString`, `_logger`)
- **Use the most restrictive accessibility that satisfies the requirement** — don't reach for `public` by habit; widen a member's visibility only when a caller actually needs it
- **Prefer immutable properties:** use `{ get; }` or `{ get; init; }` for values set at construction and not changed afterward; use `private set` when the type mutates the value internally; reserve `public set` for properties external callers must genuinely reassign
- **Prefer `record` types for immutable data** — DTOs, value objects, and result/config models — for init-only properties and value equality. Keep `class` for types with identity or mutable state — e.g. persistence/ORM entities, where value-equality semantics break change tracking
- **Exception — serialization/binding types:** types materialized by a serializer, ORM, or model binder (System.Text.Json, ASP.NET model binding) may expose whatever setters those frameworks require — don't fight the framework to satisfy these rules

## Unit Test Standards

These standards cover unit tests only.

## Smoke Test Standards

**Definition:** A smoke test is the absolute minimum automated check required to prove that a deployed application is online, reachable, and fundamentally functional. It does not verify correctness; it verifies availability.

### When to write smoke tests

- **All web applications:** Every deployed web application is required to have at least one smoke test.
- **API endpoints:** Key API routes should have smoke tests that verify they respond with the expected status code.

### How to write smoke tests

- Smoke tests should be simple, fast, and focused on "is it running?" — no business logic verification.
- Use HTTP calls to verify endpoints respond (primarily status code checks, not payload validation).
- Smoke tests must be idempotent and safe to run against any environment (strictly no data mutations).
- Keep them in a dedicated test project or script (e.g., `*.SmokeTests` or a pipeline script).

**Example (bash/curl):**
```bash
# Good: Only checking if the API is reachable and returning 200 OK
HTTP_STATUS=$(curl -s -o /dev/null -w "%{http_code}" https://api.environment.com/health)
if [ "$HTTP_STATUS" -ne 200 ]; then
  echo "Smoke test failed: API returned $HTTP_STATUS"
  exit 1
fi
```

### Pipeline integration

- Smoke tests should be added as a post-deployment step in CI/CD pipelines. They run post-deployment, not during the build phase.
- If a smoke test fails, the pipeline should report the failure (and optionally trigger a rollback if the pipeline supports it).

### When to write unit tests

- **New functionality:** All new code that contains logic (conditionals, calculations, transformations) must have accompanying tests
- **Bug fixes:** Every bug fix must include a test that reproduces the bug and verifies the fix — this prevents recurrence
- **Refactoring:** Before refactoring existing code that lacks test coverage, add tests for the current behavior first, then refactor. This prevents silent regressions.
- **Exceptions:** Tests are not required for:
  - Pure configuration changes, documentation, and prompt/skill templates
  - Simple pass-through wiring (e.g., DI registration)
  - UI-specific code that cannot be unit tested (e.g., view layouts, animations, platform-specific rendering)
  - Code where creating a test fixture would require disproportionate effort relative to the risk — use judgment, but document why tests were skipped in the PR description

### How to write unit tests

- Use the Arrange/Act/Assert pattern with comment separators
- Name tests as `MethodName_Scenario_ExpectedBehavior`
- No magic numbers — extract numeric literals into named `const` locals at the top of each test method
- Keep constants local to each test, not shared at the class level — each test should be readable in isolation
- Cover edge cases: partial state changes, error/exception propagation, no-op when inputs are unchanged
- Include at least one negative test (invalid input, failure scenario) per method under test
- Tests should verify observable behavior, not implementation details

## Integration Test Standards

### When to write integration tests

- **Database access:** When new or modified code reads from or writes to a database, add integration tests that run against a real database (not mocks) to verify queries, mappings, and constraints.
- **New functionality with data layer changes:** Any new repository methods, stored procedure calls, or schema-dependent logic should have integration tests.
- **External API access:** This decision is team-decided per project. Some teams prefer contract/mock tests for external APIs; others prefer live integration tests in a staging environment.

### How to write integration tests

- Use a dedicated test project (e.g., `*.IntegrationTests`). Do not mix integration tests into unit test projects.
- Tests should be **isolated**: each test should set up its own data and clean up after itself (or use transactions that roll back).
- Use the same Arrange/Act/Assert pattern as unit tests, and name tests with the identical convention: `MethodName_Scenario_ExpectedBehavior`.
- Integration tests must be assigned a different test category or trait so they can be separated from unit tests in CI and run on different schedules or against different environments.

## End-to-End (E2E) Test Standards

### When to write E2E tests

- **Core User Journeys:** Every web application must have E2E tests covering its critical paths (e.g., login, primary data submission, checkout flows).
- **Per-Project Basis:** E2E frameworks and specific testing targets are maintained per project. Teams may choose the framework that best fits their needs (e.g., Playwright, Selenium, Cypress).

### How to write E2E tests

- Treat E2E tests as black-box tests. They should interact with the application strictly through the rendered DOM (clicking buttons, filling inputs) rather than testing internal implementation state.
- Ensure E2E tests are resilient by relying on unique accessibility roles, data attributes (`data-testid`), or labeled text. **Avoid targeting fragile CSS selectors or dynamic layout classes.**
- Tests should clean up their own state or run in isolated sandbox environments (like Playwright browser contexts) to prevent data collision.

### Pipeline integration

- E2E tests should be wired into the CI/CD pipeline to block deployment to production if a critical user journey is broken.
- Depending on the speed of the test suite, E2E tests can run post-deployment in a staging environment before manual sign-off, or against ephemeral preview environments during the PR validation phase.

## Agent Compatibility

These standards and skills (`plugins/`) are configured for the Claude Code toolchain (`.claude-plugin/marketplace.json`) but can be compiled into Google **Antigravity** skill format using a translation script.

- **To compile Claude plugins into Antigravity `SKILL.md` structures**, run `python scripts/antigravity-sync.py`.
- This compiles plugin sources to `~/.gemini/antigravity/skills/<name>` (user-global, available in every workspace).
- **DO NOT** manually edit files in `~/.gemini/antigravity/skills/`. They are overwritten on compilation. Edit the primary sources in `plugins/`!

## Model Selection and Token Efficiency

### Task-to-model mapping

**Opus — deep reasoning required:**
- Code reviews (`/deep-review`) — multi-file analysis, security auditing, architectural assessment
- Large refactors spanning multiple files or changing public APIs
- Story improvement (`/improve-stories`) — codebase research + structured writing
- Complex debugging requiring cross-module reasoning

**Sonnet — standard development work:**
- Feature implementation with clear requirements
- Bug fixes with a known root cause or small scope
- Writing tests for existing code
- Documentation changes with codebase research

**Haiku — mechanical or formulaic tasks:**
- Generating commit messages, PR descriptions (`/craft-pr`, `/craft-commit`)
- Simple file lookups, formatting, renaming
- Staging commands (`/craft-stage`)
- Subagent work with narrow, well-defined prompts (e.g., "fetch this issue and return the body")

*Note: Model selection is a guideline, not a hard rule. Complex edge cases may need escalation to a more capable model.*

### Context vs. Token Savings

- Never sacrifice code context for token savings during a deep review. Quality and architectural verification require full file context.
- Reserve token-aggressive strategies (like diff-only analysis) for mechanical summarization tasks (e.g., commit messages, PR descriptions).
- Constrain subagent outputs: When writing prompts for intermediate subagents or plugins, ask the LLM to return succinct formats (like IDs, line numbers, or booleans) instead of conversational explanations to minimize expensive output tokens.

## Tool Usage

- Prefer core tools (e.g., Read, Edit, Write, Grep, Glob, Agent, Bash) over MCP or other tools that require permission prompts — minimize interruptions to maximize velocity
- When core tools are insufficient or significantly less efficient, external tools and custom scripts (Python, etc.) are acceptable
- **Avoid writing temp files to pass text to CLI commands.** Each file write is one more action to approve, by a prompt or the auto-mode classifier. Instead, use a heredoc to pass content inline:
  ```bash
  gh issue edit 42 --body "$(cat <<'ENDOFBODY'
  Markdown body with `backticks`, $variables, and "quotes" preserved.
  ENDOFBODY
  )"
  ```
  The single-quoted `'ENDOFBODY'` delimiter prevents shell expansion. Use a unique delimiter (`ENDOFBODY`, not `EOF`) to avoid early termination if the content itself contains shell examples with `EOF`. When a tool genuinely requires a file path (e.g., `--body-file`, `@file`), combine the file write and the consuming command in a single Bash call to avoid a separate approval for the write.
- If a particular external tool or workflow pattern is used repeatedly across multiple sessions, suggest creating a skill to wrap the common usage
- **Don't capture command output with shell redirection (`>`, `>>`).** A redirect turns a read into a file write: once it is approved, by a prompt or by auto mode, `cmd > path` overwrites whatever is at `path`. Use a redirect-free alternative instead:
  - **Prefer the core `Read`/`Grep`/`Glob` tools** over shelling out and redirecting output to a file to search later — this is the primary alternative. Bare read utilities (`grep`, `head`, `tail`, `cat`) can read any file on the system; the core tools cover the same need and are the sanctioned path.
  - **Pipe directly to the consumer** (`git log --oneline | grep fix`) rather than redirecting to a file. The consumer segment may still prompt, but piping never overwrites a file the way `>` can — the overwrite is the risk redirection uniquely adds.
  - **Use the `Write` tool** (intentionally permission-gated) for scratch files you need to keep, not `cmd > file`. See **Pasted Log Handling** below.
- **ADO MCP: always resolve repository GUIDs before creating PRs.** `repo_create_pull_request` requires a repository GUID for `repositoryId` — passing a name or `Project/Name` produces misleading errors. Call `repo_get_repo_by_name_or_id` first to resolve the name to a GUID.
- **ADO MCP: always pass `project` to `wit_*` and `repo_*` tools.** The `project` parameter is optional on most ADO MCP tools, but omitting it triggers an interactive project-picker prompt that interrupts the flow. Parse the project name from `git remote -v` and pass it explicitly. The project is the first path segment after the org in both URL formats: `https://dev.azure.com/<org>/<project>/_git/<repo>` → `<project>`, and `https://<org>.visualstudio.com/<project>/_git/<repo>` → `<project>` (URL-decode `%20` and similar). If the current working directory is not an ADO-hosted repo, ask the user once and reuse the answer for the rest of the session.

## Working Safely With Permissions

The team recommends auto mode, where a classifier judges each tool call. The team settings (`standards/settings.json`) are built for it:

- **Nothing is pre-approved.** A matching `allow` rule skips the classifier, so the team file's `allow` list is empty. Auto mode still approves read-only actions in the working directory by itself; what the classifier judges is mostly network reads (`gh`, MCP tools) and anything that writes.
- **`ask` rules prompt in auto and default modes** (in `dontAsk` mode they deny), even when a skill or your own settings pre-approve the command, and you cannot opt out of them personally — the next sync re-adds them. They cover force pushes, `--amend`, flags that write files, read outside the repo or print tokens (`--output`, `--contents`, `--no-index`, `--ext-diff`, `--textconv`, `--show-token`), and `az`/`gh` forms that can name another host (any `az ... --org`, and `gh` with a URL or a `HOST/OWNER/REPO` repo).
- **Every Azure DevOps CLI command asks**, reads included (`az boards`, `az repos`, `az pipelines`, `az devops`, `az artifacts`): without `--org`, `az` picks the organization from the repo's git remotes and sends your credential to that host unless `--detect false` is passed, and no rule can require a flag. Read Azure DevOps through the ADO MCP read tools instead. When you do run `az`, pass `--detect false` and leave out `--org`, so it uses only your configured default (`az devops configure --defaults organization=<org-url>`, which setup-env sets to the team's organization when you have none).
- **Old team grants (withdrawn 2026-11).** The team file used to allow read-only commands (`git log`, `gh pr view`, ADO and New Relic MCP reads, …). Re-running setup-env removes them from your `~/.claude/settings.json` (only that file: copies in a project's `.claude/settings.json` or `.claude/settings.local.json` stay until you delete them) and prints each one; until you do, they keep skipping the classifier, and the `ask` rules cover their known dangerous flags, not every possible one. A personal entry with exactly the same text is removed too; to keep it, write it in another form (`Bash(git log *)`).
- **In prompt mode**, pre-approve the reads you want in your own settings, in the shapes `standards/validate-settings.py` accepts: a specific subcommand such as `Bash(git log *)` (not `Bash(git log:*)`, which setup-env removes as a withdrawn team grant), never a bare `git`/`gh`/`az`, `gh api`, or `git config` without `--get`.

Neither the classifier nor the rules control *how* a command is shaped, so both rely on the agent acting in good faith. Three rules keep the workflow both smooth and safe:

- **Never engineer around a permission prompt.** A prompt is a safety checkpoint the user relies on, not an obstacle to route around. Do not split, reorder, obfuscate, base64/hex-encode, alias, or otherwise reshape a command to dodge the matcher or the classifier, or to suppress a prompt. If an action needs approval, run it plainly and let it prompt — the user decides. Wanting to avoid an interruption is never a reason to disguise what a command does. (This is also why command chaining matters: Claude Code splits compound commands and judges every segment, so one unapproved segment sends the whole command to the classifier or a prompt — do not treat that as friction to be avoided.)
- **Read with least privilege.** Prefer the core `Read`/`Grep`/`Glob` tools (the sanctioned, workspace-oriented path) over shelling out to `grep`/`cat`/`head`/`tail`. When you must shell out, scope to the repository or working tree — do not `grep -r /`, and do not use `git grep --no-index` or `git diff --no-index` to reach files outside the repo. Read only what the task actually needs; breadth of access is a liability, not a convenience.
- **Never move sensitive data across the read→network boundary.** Reading a file into context is safe; sending its contents outward is the risk no permission rule can police for you. Do not pipe or pass output that may contain secrets, tokens, connection strings, or PII into a network or publish command (`curl`, `gh api`, `az rest`, `az devops invoke`, webhooks, or any MCP write tool). Discovering a credential raises your caution level — it is never an input to your next command. (See **Secret Handling** below.)

## Pasted Log Handling

When the user pastes a log longer than ~100 lines (device log, server log, CI log, stack trace, config dump, test output, etc.), the **first action** should be to `Write` the content to a scratch file so later turns can `Grep` / `Read` against it rather than re-tokenizing the full paste. The ~100 line threshold is approximate — below that size the write + grep overhead exceeds the benefit. (This is distinct from the "avoid temp files" rule in Tool Usage above, which governs passing text to CLI commands; here the file is for Claude's own later analysis.)

**Where to write:** default to the system temp directory — `/tmp/pastedlog-<unix-epoch-seconds>.txt` on Unix/macOS (e.g. `/tmp/pastedlog-1714567890.txt`), or `$env:TEMP\pastedlog-<unix-epoch-seconds>.txt` on Windows. When the user wants cross-session persistence ("come back to this log tomorrow"), write to `.claude-scratch/` in the repo root instead — and before the first write, verify `.claude-scratch/` is listed in the repo's `.gitignore` and append it if not. Pasted logs frequently contain tokens, connection strings, and PII; `/tmp/` is world-readable on multi-user hosts, so when the paste is likely to contain secrets prefer `.claude-scratch/`.

**Correlation tasks:** for work spanning many events, delegate to an `Agent({subagent_type: "general-purpose"})` with just the file path. The sub-agent reads and summarizes inside its own context window; only the compact result comes back to the main thread.

**Multi-turn pastes:** when the user pastes additional chunks of the same log across multiple turns, append to the existing scratch file with a short `--- chunk N ---` separator rather than creating new files.

**Cleanup:** delete the scratch file when the investigation wraps. `/tmp/` typically self-cleans on reboot; `.claude-scratch/` does not.

The first-paste token cost is unavoidable, but every follow-up query avoids re-tokenizing the full paste.

## Log Timezone Conventions

When cross-referencing logs from multiple sources (client ↔ server, CI ↔ deploy target, monitoring ↔ application, etc.), **always normalize all timestamps to UTC before building a timeline or drawing causal conclusions.**

Before using any timestamp from a log dump, explicitly identify its timezone:

- **Server logs:** assume UTC for cloud-managed services (Azure/AWS/GCP); for on-prem servers (journald, Windows Event Log), check the host's timezone — defaults are typically server local time, not UTC.
- **Client/device logs:** look for a timezone marker in the log itself — e.g., a line like `Timezone: America/Denver (UTC-0700)` in a diagnostic context block, a config dump header, or log metadata. If no marker is present, ask the user before proceeding — do not infer it from surrounding context.
- **CI logs:** check the CI runner's timezone setting (usually UTC, but some self-hosted runners differ).
- **Container/Kubernetes logs:** check the pod/container `TZ` env var (usually UTC but not guaranteed).
- **Application logs from libraries:** check the library's default (some log in local time, others in UTC).

When reporting a correlated timeline back to the user, always label timestamps explicitly with their timezone (e.g. `22:35:14 UTC`, `16:35:14 MDT (America/Denver)`) — pair common abbreviations with an IANA identifier when precision matters. Prefer UTC in final timelines; include local-time annotation only when it adds clarity (e.g. "business hours" reasoning).

A common source of bug-report confusion is a user reporting an event time in their local timezone and a developer comparing it against server UTC without realizing the offset. Treat every user-reported time as local unless the user explicitly says "UTC".

Combined with the scratch-file pattern above, timezone normalization becomes a step during extraction rather than a retrofit during correlation.

## Troubleshooting Failures

When a deployment, infrastructure operation, or third-party integration fails with an unexpected error:

- **Do not retry the same operation with variations.** If it failed twice with the same error, a third attempt with slightly different flags won't help.
- **Search for known issues first.** Before diagnosing further, search GitHub issues, Stack Overflow, and vendor docs for the exact error message or platform/version combination. This takes seconds and often surfaces known bugs or unsupported configurations.
- **State your confidence level.** If speculating about a root cause, say so explicitly rather than presenting it as a conclusion. "I suspect X but haven't confirmed" is better than "X is the issue."
- **Ask: could this be a known limitation?** Especially with preview/new runtime versions, unsupported plan types, or region availability — these are commonly documented in vendor issue trackers.

### Separate the failure from whatever escalated it

A build or test command often fails on a condition that is only fatal because a project setting made it fatal. Read the whole error line rather than just the message: `error NU1900: Warning As Error: ...` is a **warning** that something promoted.

This is the usual reason the "don't retry with variations" rule gets violated — each new flag targets the underlying condition, while the escalation that actually stopped the build goes untouched.

- **Check whether the code is natively an error.** Grep the build config for the promotion: `TreatWarningsAsErrors`, `WarningsAsErrors`, `-Werror`, `-D warnings`, `--strict`, `set -e`, or an explicit code list — in `Directory.Build.props`, `.csproj`, `pyproject.toml`, `Makefile`, or the CI yaml.
- **Suppress the specific code, not the policy.** `-p:NoWarn=NU1900` beats `-p:TreatWarningsAsErrors=false`: the first unblocks one known-benign condition, the second masks every real defect for the rest of the run.
- **Note that a suppression is a local workaround.** It belongs in the command you run and in the PR description as a reproduction recipe — not committed into the build config, unless the team has agreed the code is benign everywhere.

**Worked example.** `dotnet test` failed with `NU1900` because a private package feed was unreachable. The feed genuinely was unreachable, but that is normally a warning; `TreatWarningsAsErrors=true` in `Directory.Build.props` is what stopped the build. `-p:NoWarn=NU1900` ran the full suite offline against already-restored packages. `--no-restore` and disabling the audit both failed, because neither addressed the promotion — and chasing feed credentials would have been the wrong fix entirely.

## GitHub Issue Relationships

GitHub's "Relationships" feature (Blocked by / Blocking) can be managed via `gh api graphql`.

### Get issue node IDs

Single issue:
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    issue(number: 123) { id number title }
  }
}'
```

Multiple issues (use aliases — `issues` doesn't support a `numbers` filter):
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    a: issue(number: 445) { id number title }
    b: issue(number: 446) { id number title }
    c: issue(number: 447) { id number title }
  }
}'
```

### Create "blocked by" relationships

**Schema:** `addBlockedBy(input: { issueId: BLOCKED_ISSUE, blockingIssueId: BLOCKING_ISSUE })`

- `issueId` = the issue that IS blocked (the dependent)
- `blockingIssueId` = the issue that BLOCKS it (the dependency)

Single relationship (e.g., #446 is blocked by #445):
```bash
gh api graphql -f query='
mutation {
  addBlockedBy(input: {
    issueId: "<NODE_ID_OF_446>"
    blockingIssueId: "<NODE_ID_OF_445>"
  }) {
    issue { number title }
  }
}'
```

Batch — multiple relationships in one mutation (use aliases):
```bash
gh api graphql -f query='
mutation {
  a: addBlockedBy(input: { issueId: "<ID_446>", blockingIssueId: "<ID_445>" }) { issue { number } }
  b: addBlockedBy(input: { issueId: "<ID_447>", blockingIssueId: "<ID_445>" }) { issue { number } }
}'
```

### Remove relationships

```bash
gh api graphql -f query='
mutation {
  removeBlockedBy(input: {
    issueId: "<NODE_ID_OF_BLOCKED_ISSUE>"
    blockingIssueId: "<NODE_ID_OF_BLOCKING_ISSUE>"
  }) {
    issue { number }
  }
}'
```

### Query existing relationships

```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    issue(number: 447) {
      number
      title
      blockedBy(first: 10) { nodes { number title } }
      blocking(first: 10) { nodes { number title } }
    }
  }
}'
```

Batch — verify relationships across multiple issues:
```bash
gh api graphql -f query='
query {
  repository(owner: "<OWNER>", name: "<REPO>") {
    a: issue(number: 446) { number blockedBy(first: 5) { nodes { number title } } }
    b: issue(number: 447) { number blockedBy(first: 5) { nodes { number title } } }
    c: issue(number: 448) { number blockedBy(first: 5) { nodes { number title } } }
  }
}'
```

### Gotchas

- `issues(numbers: [...])` does **not** exist in the GraphQL schema — use aliases (`a: issue(number: N)`) to batch
- `addBlockedBy` is **not idempotent** — calling it twice for the same pair will error
- Node IDs are opaque strings (e.g., `I_kwDOQOqPc871pGVo`) — always fetch them fresh

## Secret Handling

Secrets observed during code exploration (passwords, API keys, connection strings with embedded credentials, tokens) are **read-only context** — never inputs to tool calls.

- Do **not** extract a credential from a grep/read result and feed it into a `Bash`, `PowerShell`, or MCP call (sqlcmd, curl, gh auth, etc.). Even if the credential is sitting in plaintext on disk, treating it as a free input for your own commands is the same class of mistake as logging it.
- Do **not** echo, summarize, or restate observed credentials in responses to the user beyond what is strictly needed to flag them (e.g., "Program.cs has a hardcoded password — that should be moved to Key Vault").
- When you need to query a system that requires authentication, ask the user to run the command themselves (using the `! <command>` pattern) or to provide the credential via an env var / managed identity that you reference symbolically — never paste the literal.
- Discovering a credential should raise your caution level for that file, not lower it.

## No Attribution

- Never add `Co-Authored-By` trailers, "generated by" footers, or any other attribution metadata to commit messages, PR titles, PR descriptions, issue comments, or any other generated output

## Git Push Safety

- **Never push to `main` or `master`** — all changes must go through pull requests
- **Never force push** (`--force`, `-f`, `--force-with-lease`) to any branch
- **Always create new commits instead of amending** — amending requires force pushing to sync with the remote. When a pre-commit hook fails, fix the issue and create a new commit; do not `--amend` the previous one. Only amend if the user explicitly requests it and acknowledges the force push consequence.

## Reading Git Config Safely

When **reading** a git config value, always put the read flag *before* the key:

- ✅ `git config --get user.email`
- ❌ `git config user.email --get` <!-- footgun-allow: intentional counter-example -->

The second form parses `--get` as the **value** and silently *sets* `user.email` to the literal string `--get` (exit 0, no output — so it looks like it worked). In a worktree this writes to the shared common `.git/config`, corrupting the author identity for **every** worktree of the repo. In a repo with a `.commit-email-rules` file, pushing the commits made after that is then refused; elsewhere they are misattributed to `--get`. The same ordering trap applies to `--get-all`, `--get-regexp`, and `--unset` — flag first, key second.

**Recovery** — if `git var GIT_AUTHOR_IDENT` shows a bogus email (e.g. `--get`):
1. Find where the bad value lives: `git config --show-origin --get user.email`
2. Remove it: `git config --unset user.email` (repeat per scope if it was set at more than one level), then re-set the correct address: `git config user.email "you@example.com"`.

## Commit Email

Each repository should use a consistent commit email that matches its hosting platform's identity:
- **ADO repos:** Use the email matching your Entra ID (AAD) identity — this is what the ADO web interface uses for commits and what ADO matches for licensing attribution
- **GitHub repos:** Use the email associated with your GitHub account

The global `pre-push` hook enforces this when a `.commit-email-rules` file exists in the repo root: it refuses to push new commits with another email, and says how to fix them. Add this file to any repo that needs enforcement:
```
# .commit-email-rules
domain=example.com
```

To configure email automatically, use `includeIf` in `~/.gitconfig`. Two approaches:

**By remote URL (recommended, Git 2.36+)** — matches based on the remote origin, no directory reorganization needed:
```gitconfig
[includeIf "hasconfig:remote.*.url:https://dev.azure.com/<ORG>/**"]
    path = ~/.gitconfig-work
[includeIf "hasconfig:remote.*.url:git@ssh.dev.azure.com:**/<ORG>/**"]
    path = ~/.gitconfig-work
```

**By directory** — requires repos grouped under a common parent:
```gitconfig
[includeIf "gitdir:~/work/"]
    path = ~/.gitconfig-work
```

Then in `~/.gitconfig-work`:
```gitconfig
[user]
    email = yourname@your-work-domain.com
```

Add all email variants as alternate emails in your ADO profile (User Settings > General > Emails) so historical commits from other addresses are attributed correctly.

## Git Hygiene Before New Work

Before starting any new unit of work (picking up an issue, beginning a task that will produce code changes), verify the local git state:

1. Run `git status` to check the current branch and working tree
2. If not on `main`, switch to `main` (stash uncommitted changes if needed)
3. Run `git fetch origin main` and compare local `main` to `origin/main`
4. If local `main` is behind, run `git pull` to catch up
5. Create a new branch from the up-to-date `main` (see **Branch Naming and PR Linking** below for the format)

Do not start work on an existing feature branch unless the user explicitly asks to continue work on that branch.

**Context hygiene:** Run `/clear` before starting a new unit of work (e.g., `/clear` then `/start-work`). Starting work almost never needs the prior conversation history, and a clean context keeps the new task focused and cheaper. Type the two prompts in succession — the clear is instant. Note this is a *user* habit, not something a skill can do for you: a skill runs inside the context it would clear, so it cannot reset its own history before executing (the "self-clearing paradox"). The harness has no hook or setting that clears context either.

## Branch Naming and PR Linking

**Branch naming:** Create branches as `branches/<issue-number>-<kebab-case-slug>` (illustrative: `branches/305-duplicate-notifications-ios`). Include the issue or work-item number when one exists; when no tracked item exists, use `branches/<kebab-case-slug>` with no numeric prefix. If a branch resolves multiple issues, use the primary issue number in the branch name and list the rest in the PR body via additional `Closes #N` lines. Use only lowercase letters, numbers, and hyphens — compatible with both GitHub and Azure DevOps. Keep slugs under ~50 characters so they don't trip shell tab-completion or filename-length limits.

**PR linking:** When a PR resolves an existing issue, include `Closes #<number>` or `Fixes #<number>` in the PR body so GitHub auto-closes the issue when the PR merges into the default branch. GitHub also honors `Resolves`, `Closed`, and `Fixed` — prefer `Closes`/`Fixes` for team consistency. For ADO work items, include `AB#<id>` in commit messages or the PR description to create a work-item link. Note that `AB#<id>` alone does **not** auto-close the work item — auto-close requires the PR to be set to auto-complete with the appropriate work-item transition rules configured.

## Mark Work Items Active

After creating the feature branch but before any code research or changes, update the work item state:

- **GitHub Issues:** Self-assign with `gh issue edit <number> --add-assignee @me`
- **ADO work items:** Move state to Active using the appropriate update tool

**Exceptions — do NOT change state when:**
- Improving/grooming stories (e.g., `/improve-stories`)
- Reviewing or reading an issue without starting implementation
- The user explicitly says not to change state

## Pre-PR Checklist

When asked to push a branch or create a pull request, remind the user to run `/deep-review` on the current branch if they haven't already done so during this session. Keep the reminder to a single sentence — do not block the push or PR. Do not auto-invoke `/deep-review`; always let the user decide.

## Phased Work

When an issue defines phased work (Phase 1, Phase 2, Phase 3), ship each phase as a separate PR — even when the phases feel small. Interaction bugs between phases (e.g., a new tri-state return value meeting existing binary assumptions in callers) only surface when the phases are integrated. Separate PRs catch these incrementally during review instead of requiring multiple fix-up commits after the fact.

## PR Size and Splitting

Large PRs are harder to review thoroughly, harder to revert safely, and harder to fit in a reviewer's working memory. Before opening a PR, check whether it can be split.

### When to split the work

- **One story covers multiple independent features.** Split the story first, then ship one PR per feature. A story like "rebuild these four back office apps" is four PRs, not one.
- **A feature requires new shared infrastructure.** Land the infrastructure PR first (externalized config, new base classes, shared utilities, framework patterns), wait for it to merge, then bring the feature branch up to date with `main`. The feature PR should not introduce infra that future features will also consume.
- **A PR mixes refactoring with new functionality.** Renames, reorganizations, and "while I was in there" cleanups go in their own PR. Mixing them with feature work obscures both.
- **A PR touches multiple unrelated UI surfaces.** Expanding an existing feature tile (e.g., a profile panel) and adding a new standalone dashboard are separate units of work.

### Size guideline

Aim for PRs under ~800 lines of functional change AND under ~20 files touched (excluding generated code, test fixtures, and one-type-per-file boilerplate that inflates line count without adding cognitive load). Exceeding either signal warrants a scope re-examination. PRs that must exceed either limit should include a one-paragraph justification in the description explaining why the work could not be split — and should still try. You can ask `/deep-review` to weigh in on scope alongside its other checks.

### Signs a PR is too large

- Touches multiple unrelated features or UI surfaces
- Contains both refactoring and new functionality
- Introduces shared infrastructure that the current feature does not strictly require
- Takes ~45 minutes or more for a reviewer to work through
- Has commits with mismatched scope (e.g., "add feature X" alongside "refactor shared utility Y")

### Before opening a PR, run this check

1. List every commit on the branch. Do they all serve the same story?
2. Are there commits that could have merged to `main` earlier in the branch's life without the rest? Those should have been separate PRs.
3. Does the PR description need multiple "Also, this change..." paragraphs? That's a sign of scope creep.

<!-- Keep in sync with plugins/deep-review/commands/deep-review.md preamble -->
## Code Review Standards

When reviewing code (PRs, branches, or staged changes), apply rigorous scrutiny. The goal is to catch problems before they ship, not to be agreeable.

- **Default to skepticism** — assume there are problems until proven otherwise
- **Read every line of every diff.** Do not skim. Understand what each change does and why.
- **Review what's NOT there** — missing error handling, tests, edge cases, and documentation are all defects
- **Question the premise** — is this the right thing to build? Could a simpler approach work?
- **Flag unnecessary complexity** — every line of code is a liability; if a 5-line change could replace a 50-line change, say so
- **Trace unintended consequences** — check callers, state mutations, timing, and boundary conditions
- **Audit assumptions** — list and verify every assumption the code makes; flag those without validation
- **Demand test coverage** — "hard to test" means the code needs restructuring, not a pass on testing
- **Calibrate severity against standards** — when CLAUDE.md or documented standards explicitly prohibit a pattern, grade violations as warnings or blockers, not optional suggestions, regardless of whether pre-existing code also violates the rule; existing violations do not grandfather new ones

## PR Review Comment Anchoring

When posting inline review comments on a PR (GitHub or Azure DevOps), anchor each comment to a line in a file the PR **actually modifies**. Both platforms render the "Files Changed" view by walking the PR's diff, so an anchor on an unchanged file is the wrong target — but the two platforms fail differently: GitHub's review-comment API usually **rejects** an off-diff line position outright with an error, while Azure DevOps **accepts** the thread but renders it only in the Overview tab, where the author is likely to miss it.

A natural anchor candidate is "where the symptom manifests" — a caller, downstream consumer, or test file lacking coverage. These are often unchanged by the PR and therefore the wrong anchor. The correct anchor is the **changed line that introduces the symptom**; describe the symptom site in the comment body.

Before posting, verify each target file is in the diff (where `<base>` is the PR's target branch, e.g. `main`; fetch it first so the comparison isn't against a stale ref):

```bash
git fetch origin <base>
git diff --name-only origin/<base>...HEAD
```

If anchoring on a changed line is genuinely impossible (e.g. the whole point is to propose a change to a file the PR doesn't touch), post as a PR-overview comment with no file/line anchor — never anchor on an unchanged file.
