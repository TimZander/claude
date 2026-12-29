# tzander-skills

A Claude Code plugin marketplace for community plugins and skills by Tim Zander.

## Quick Start

### Register the marketplace

```
/plugin marketplace add TimZander/claude
```

### Install a plugin

```
/plugin install plugin-name@tzander-skills
```

### Browse available plugins

Run `/plugin` and select **Discover** to browse all available plugins from registered marketplaces.

## Marketplace Structure

```
.claude-plugin/
  marketplace.json      # Marketplace registry (lists all available plugins)
plugins/                # First-party plugins
external_plugins/       # Community-submitted plugins
hooks/                  # Git hook scripts and manifest
standards/              # Team coding standards source
```

## Environment Setup

Run the setup script to bootstrap your local environment — installs global git hooks and syncs team coding standards into `~/.claude/CLAUDE.md`.

**macOS / Linux:**

```
./setup-env.sh
```

**Windows (PowerShell):**

```
./setup-env.ps1
```

Re-run after pulling updates to pick up new hooks, standards or permission rules. Permission changes reach your machine only when you re-run it, and the sync only adds, with one exception: an `allow` or `ask` entry the team file once held and has withdrawn is removed from your `~/.claude/settings.json`. It prints each one it removes and keeps the previous file as `~/.claude/settings.json.team-sync.bak`. If a sync step cannot finish, setup still runs the other steps and exits with an error.

### What it does

1. **Git hooks** — Installs a global `pre-push` hook (via `core.hooksPath`) that blocks pushes to `main`/`master`, asks before force pushes, and refuses commits with the wrong email in repos that have a `.commit-email-rules` file. A small `pre-commit` hook only runs the repo's own, which git otherwise skips. Hooks are configured in `hooks/hooks.json`.
2. **Team standards** — Syncs `standards/CLAUDE.md` into `~/.claude/CLAUDE.md`, between the `TEAM-STANDARDS` START and END marker lines. Everything outside those markers is yours and is kept exactly as written. Before each update the previous file is copied to `~/.claude/CLAUDE.md.team-sync.bak` (one copy, replaced on the next update; it holds your personal content too, so keep it out of anything you publish).
   - If the markers are damaged (one missing, duplicated, or not on a line of its own), setup changes nothing in that file, finishes the other steps, and exits with an error. Fix the markers by hand — or delete the whole team block, markers included, so it is re-appended — then re-run.
   - On Windows PowerShell the file must be UTF-8; setup refuses to rewrite a file in another encoding rather than altering your text.
3. **Team settings** — Merges `standards/settings.json` into `~/.claude/settings.json`: `ask` rules that prompt even in auto mode (force pushes, `--amend`, most remote deletes, `--no-verify` on push or commit, some commands that can print credentials), and `attribution` turned off for commits and PRs. The team file pre-approves no commands; the team recommends auto mode, where a classifier judges each call. Your own entries are kept, except an `allow` or `ask` entry with exactly the text of one the team withdrew (`standards/withdrawn-allow.json`), which is removed. To keep such an entry as your own rule, write it in another form, e.g. the exact command `Bash(git log --oneline -20)` instead of `Bash(git log:*)`. Only `~/.claude/settings.json` is cleaned: the same entry in a project's `.claude/settings.json` or `.claude/settings.local.json` stays until you remove it, and nothing checks the commands it allows.

### Working with the permission rules

- **`ask` rules prompt in auto and default modes**, even when a skill or your own settings pre-approve the command, and in `dontAsk` mode they deny. You cannot opt out of them personally; the next sync re-adds them.
- **Avoid the Azure DevOps CLI for reads.** Without `--org`, `az` picks the organization from the repo's git remotes and sends your credential to that host, unless you pass `--detect false`. Read Azure DevOps through the ADO MCP tools instead. When you do run `az`, pass `--detect false` and leave out `--org`, so it uses only your configured default, which setup sets to the team's organization when you have none.
- **If you don't use auto mode**, pre-approve the reads you want in your own settings, as exact commands such as `Bash(git log --oneline -20)`. A trailing `*` covers every flag: `Bash(git log *)` also allows `--output=<file>`, which overwrites a file, `Bash(git config --get *)` allows `--file`, which reads any file, and `Bash(gh pr view *)` allows `-R <any host>`. Never pre-approve a bare `git`, `gh` or `az`, `gh api`, or `git config` without `--get`.

### Per-repo opt-out

The `pre-push` hook applies globally to all repos on your machine. To allow pushing to `main` in a specific repo (e.g., personal projects), create a `.allow-push-main` file in that repo's root:

```
touch .allow-push-main
```

Add it to `.gitignore` so it stays local. Team repos should **not** include this file.

## Running the Tests

`scripts/all-tests.txt` lists every test in the repository, the ones CI runs and the ones it doesn't. `scripts/run-all-tests.sh` runs them all, or the ones you name, with git kept away from your own config and hooks. It prints a summary and the tail of each failure.

```bash
bash scripts/run-all-tests.sh             # every test
bash scripts/run-all-tests.sh sdd-smoke   # only these; --list prints the names
```

**On Windows, run them in WSL.** Git Bash starts processes slowly, and endpoint-security software can make each start take most of a second, so suites that take 2 minutes in CI can take 20 or more in Git Bash. `scripts/Invoke-TestsInWsl.ps1` copies your working copy, including uncommitted and untracked changes, into a clone on WSL's own filesystem, runs the list there, and then runs the Windows PowerShell 5.1 tests natively:

```powershell
.\scripts\Invoke-TestsInWsl.ps1                # everything
.\scripts\Invoke-TestsInWsl.ps1 sdd-smoke      # only these (skips the 5.1 tests)
```

WSL needs bash and git 2.32 or later (the runner checks). A test whose requirement is missing (python3, node 22, pwsh, Python's Pillow, `python3-venv`) is skipped and named in the summary; install them in WSL to run those tests too. A linked worktree works: the clone is made from the repository's shared git directory, at the worktree's commit.

When you add a test, add it to `scripts/all-tests.txt`. A CI step that runs under Windows PowerShell 5.1 (`shell: powershell`) also goes in the `$WindowsPowerShellTests` list in `scripts/Invoke-TestsInWsl.ps1`. `scripts/test_run-all-tests.sh` fails when either list falls behind.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to submit a plugin.

## Plugin Format

Each plugin lives in its own directory under `plugins/` or `external_plugins/` and can include:

| File/Dir | Purpose |
|----------|---------|
| `README.md` | Plugin description and usage |
| `.claude-plugin/plugin.json` | Plugin metadata |
| `commands/` | Slash commands (`.md` files with frontmatter) |
| `skills/` | Skills (`SKILL.md` with YAML frontmatter) |
| `agents/` | Agent definitions |
| `.mcp.json` | MCP server configuration |

For the full skill specification, see the [Agent Skills spec](https://agentskills.io/specification).

## License

MIT
