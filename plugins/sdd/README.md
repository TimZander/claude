# sdd

Spec-driven development on [OpenSpec](https://github.com/Fission-AI/OpenSpec). It packages the
flow proven in `painting` and `timzander.com`:
- `openspec/specs/` is the source of truth;
- one PR carries a change's spec and its code;
- fixes go through the spec;
- changes are archived in their own mechanical PR.

OpenSpec's own skills (`/opsx:propose`, `/opsx:apply`, …) still come from OpenSpec, generated at
the version each repo pins. This plugin is a layer on top of them, not a fork.

## Install

```
/plugin install sdd@tzander-skills
/sdd:init
```

`/sdd:init` sets up the current repository, or updates one set up earlier. Run it again after
updating the plugin. It works for repositories on GitHub and on Azure DevOps (Azure Repos); the
host decides which CI template it installs and how `/sdd:archive-pr` merges (see
[Azure DevOps](#azure-devops)).

`/sdd:opt-out` does the opposite for a repository that won't use sdd: it adds *This repository
doesn't use spec-driven development (sdd).* to its `CLAUDE.md` (creating the file if needed) and
commits it, so an sdd environment works there normally and never asks to set it up. It refuses
a repository that is already set up for sdd, and a `CLAUDE.md` with uncommitted changes; a
symlinked `CLAUDE.md` is followed to its target. The line is matched exactly, as written in
[`scripts/optout-line.txt`](scripts/optout-line.txt) (a quote inside a code fence doesn't count),
and running `/sdd:init` later removes it again.

### Installing the pinned OpenSpec CLI

Every checkout needs its own install, each new git worktree included. `/sdd:setup` does it, and a
session may run that without asking, because it goes ahead only when what it would run is the
default branch's, reviewed when it merged:

- it fetches the default branch from origin, then compares `package.json`, the lock files
  (`yarn.lock` too, which npm reads), `.npmrc`, everything in `scripts/sdd/`, and the files that tell
  a version manager which node to run (`.tool-versions`, `mise.toml`, `mise.lock` and the like) or
  corepack where to get npm (`.corepack.env`), as they are on disk
  (uncommitted, untracked and ignored files included), with that branch's. One of the last two kinds
  that may name other files is refused, since those files aren't compared. Only plain versions, mise's
  tasks and a short list of settings (such as `experimental`, `lockfile` and
  `idiomatic_version_file_enable_tools`) pass; everything else does not, such as mise's `[env]`,
  `[hooks]`, `[plugins]` and `include`, a `path:` version, `volta.extends` or `COREPACK_HOME`;
- it refuses a branch with `node_modules` committed, a symlink or submodule that isn't the same on
  the default branch, committed files where OpenSpec's skills and commands are generated, a lock
  file that installs a folder or file of the repository or an `.npmrc` that names one, npm
  workspaces, here or in a folder above (npm would use that folder's lock file), and a checkout that
  is a submodule;
- a worktree is usually inside the main checkout, which can have any branch checked out, and npm,
  corepack, mise, proto, fnm and Node look in the folders above too. So it also refuses when the main
  checkout, or a folder between, has a version manager's or corepack's file that isn't the default
  branch's, a `package.json` that names a node or an npm (`packageManager`, `devEngines`,
  `engines`, `volta`) unless this checkout's own settles that, or `node_modules` committed, also in a
  submodule there, and when git can't read a repository above;
- it always installs afresh, since a branch checked out earlier may have written into
  `node_modules`. That replaces the whole folder: what `npm rebuild` or `npm link` added is gone;
- `openspec init`, which it runs, gets an empty Codex folder, since it can delete prompts from
  yours;
- the comparison is the plugin's own script, never the checkout's, and when anything differs
  nothing from the checkout runs.

It trusts origin: in a clone of somebody else's fork, the default branch is only their word, so read
it first. The output names the origin.

How many commits the branch has, and what else they change, doesn't matter. A branch cut before the
default branch changed one of those files is refused until the default branch is merged into it.

When `/sdd:setup` says `left-to-person`, installing is a person's decision: a person runs the two
commands below, or asks a session to, once they have read the branch's `package.json`,
`package-lock.json`, `scripts/sdd/` and any `.npmrc` (npm obeys a project `.npmrc`: its registry,
its `git`, its `script-shell`), and the files that `/sdd:setup` named. When it names something
above the checkout, reading the branch isn't enough: first check out the up-to-date default branch
there and move away files of your own that git ignores, or use a worktree outside that folder, and
run `/sdd:setup` again. What it still names there is the default branch's own: read that, too. `/sdd:archive-pr` and `/start-work` also install by themselves, each
in a clean checkout of the default branch's tip, from that tip's lock. A session never installs any
other way on its own initiative, and nothing installs at session start, because a session can start in a checkout of a
branch nobody has reviewed yet (a PR worktree for a review, say), and anything run from it would
run that branch's code with your credentials.

```
npm ci --ignore-scripts --include=dev
node scripts/sdd/setup-agent-skills.mjs
```

The first installs the pinned OpenSpec CLI; the second generates OpenSpec's `/opsx:*` commands and
`openspec-*` skills from it (they are gitignored). `bash scripts/sdd/setup.sh` does both,
skipping only the install when `node_modules` already holds this lock file's install, and shows the
last lines of a step that fails. `--ignore-scripts` keeps dependencies' install
scripts from running, and nothing more: it doesn't make an unread lock file safe, since the lock
decides what OpenSpec is and the second step runs it. Restart Claude Code afterwards to pick up the
`/opsx:*` commands.

### The session hook

The plugin's SessionStart hook (`hooks/hooks.json`, running `hooks/session-report.sh` from the
installed plugin) only reports, as `sdd:` lines in the session's context, and only in a
spec-driven repository (`.claude/sdd-workflow.md` at the top of the git checkout that holds the
folder the session opened in); anywhere else it prints nothing. In one, it says so, then
reports: its sdd files' version when it isn't the plugin's (and which side needs updating);
OpenSpec not installed, or `node_modules` not installed from this lock file (compared both ways
with npm's install record, as `sdd-azure.mjs installed` does), with the install step above;
`node_modules` committed to the branch; the active change folders in `openspec/changes/`, read
from the folder and marked as folder names; and learning mode.

It reads files and runs nothing from the checkout: no npm, nothing in `node_modules`, no script in
`scripts/sdd/`, no OpenSpec; besides its own scripts it runs only `head`, `grep` and
`git ls-files`.
It reads only regular files, never through a symlink, and at most a fixed size (16 MiB for the
JSON it parses), and its parser is stopped after 8 seconds, so a branch can't stall a session
start; Claude Code's own limit is 15 seconds. It runs in bash (Git Bash on Windows), starting from
`/` with an empty environment plus `PATH`, `HOME`, `SYSTEMROOT` and `CLAUDE_PROJECT_DIR`, so
`BASH_ENV`, `NODE_OPTIONS`, exported functions and relative `PATH` entries don't reach it. It
doesn't tell the agent to install, archive or complete anything.

What it can't close: a branch's own `.claude/settings.json`. Claude Code applies a checked-out
branch's project settings when a session starts there, so a branch can add a hook of its own,
set `env` for the shell that launches every hook (`BASH_ENV`, `PATH`), or repoint
`enabledPlugins` and `extraKnownMarketplaces` at other plugins. Read a branch's
`.claude/settings.json` before opening Claude Code in its checkout.

### In cloud sessions

Use one cloud environment for all sdd work: **Add cloud environment…**, then paste
[`cloud-setup.sh`](cloud-setup.sh) into its setup script. A cloud session doesn't install the
plugins a repository enables in its `.claude/settings.json`, so the script does it. It adds the
`tzander-skills` marketplace (or updates it), installs `sdd`, `handoff`, `ci` and `gh`, and writes a
short `~/.claude/CLAUDE.md` that points every session at the repository's sdd workflow and carries
the session rules every repository shares: relay a long orchestrator past 300k tokens, count CI
minutes beside model spend, and take shared CI from TimZander/ci-recipes. If a repository
isn't set up yet, the session asks once, before its first change, rather than running
`/sdd:init` itself: set it up, not now, or never. "Never" runs `/sdd:opt-out`, which adds one
line to the repository's `CLAUDE.md`, *This repository doesn't use spec-driven development
(sdd).*, and commits it. Every later session reads it, so the environment works for repositories
that won't use sdd too; removing the line undoes it. An
existing environment picks up a new version of this text only when you paste the updated script
into its settings. It
installs nothing else: no shared team standards and no other plugins. `handoff` adds `/handoff`
and `/pickup`, for resuming work across a `/clear` or in a new session; `ci` adds `/ci:init`,
`/ci:update` and `/ci:minutes`.

Every step is non-fatal and it always exits 0, because a failing setup script fails the session;
problems show as `WARNING` lines in `/root/setup-script.log`. The default "Trusted" network level
allows the access it needs. It doesn't install a repository's npm packages (its result is cached
for the whole environment), and nothing else does at session start, so a cloud session in a
spec-driven repository starts without OpenSpec: the sdd scripts that need it fail, and
`/opsx:*` is missing. The session runs `/sdd:setup` when the work needs it; when that leaves it to
you, read the branch, then ask the session to run the
[install step](#installing-the-pinned-openspec-cli).
Commands generated mid-session (`/opsx:*`) appear only in a new session.

## Decisions and learning mode

The workflow asks for an ADR in `docs/decisions/` for every decision that changes behaviour,
process or tooling, and for every answer the owner gives to an open question. Small
implementation choices need none. Nothing enforces this: it's an instruction.

Learning mode records more: smaller choices, the evidence and the options rejected, and lessons
in `docs/lessons.md`. Turn it on for a repository with a line in its own `CLAUDE.md`:

```
ADR detail: learning
```

or ask for it on a single change.

## Skills

| Skill | When | What it does |
|---|---|---|
| `/sdd:spec-review <change>` | After proposing, before any code | Fresh-agent, read-only review of the change's meaning: contradictions, dangling references, untestable or ambiguous requirements, coverage, scope, undecided requirements, and three questions the code would otherwise answer by accident (existing requirements that see the new state, cost on the target device, waits that never answer) |
| `/sdd:conformance-review <change>` | After `/opsx:apply`, before the PR | Fresh-agent review of the code against the spec: every scenario tested, code does what the spec says and nothing unspecified, plus a mutation spot check on the 3 riskiest scenarios. At most 15 findings, each routed to spec, test or code |
| `/sdd:spec-fix <change>` | On any finding, UAT remark or bug | Triage, then spec delta → check → commit, then failing test, then code |
| `/sdd:setup` | When OpenSpec isn't installed in a checkout, such as a new worktree | Installs it and generates `/opsx:*`, by itself when the files that decide what runs are the default branch's; else says what differs and leaves it to a person |
| `/sdd:archive-pr` | Before new work, when a change is still active | Archive-only PR, merged without code review once it is shown to be mechanical against the current tip, within the repository's branch protection: on GitHub, CI's `archive-mechanical: success` plus its own re-run; on Azure DevOps, its own re-run only (CI there is advisory), then a completion that names the verified commit, within the branch's policies, confirmed afterwards |

`/sdd:archive-pr`, `/sdd:conformance-review` and `/sdd:setup` find the default branch with the plugin's
`scripts/sdd-default-branch.sh`: what origin reports now (`git ls-remote --symref origin HEAD`);
only when origin can't be asked or names no branch, the clone's `origin/HEAD`; else `main`. A
name origin reports that isn't a plain branch name gives `main`. Its `source=` and `reason=`
lines say when the answer is a guess, and why. Origin is asked with credential prompts off and
SSH in batch mode, unless you set up your own ssh command or variant, which may still prompt.
The script's header has the details.

`conformance-review` is the code review for every change in this flow. It checks the code
against a spec that was already reviewed for intent, so it doesn't need a general code review
alongside it. A change that decides what merges, handles secrets or runs untrusted code also gets
the built-in `/security-review` and an attack test before it merges.

## What `/sdd:init` puts in a repo

The skills live in the plugin. A repo holds only what must be there for CI or for every agent
session:

| Path | Owner | Purpose |
|---|---|---|
| `scripts/sdd/openspec.sh`, `openspec.mjs` | plugin | Runs the pinned CLI with telemetry off; never falls back to `npx`. `openspec.mjs` is its second half: it leaves the environment's secrets out |
| `scripts/sdd/check-specs.mjs`, `check-specs.sh` | plugin | Validates the specs, then again after archiving every active change (catches deltas that validate but archive into invalid specs), and checks every active change is pinned. `--worktree` checks uncommitted edits; `--no-archive` validates only, for a deploy. The `.sh` only starts the `.mjs`, for CI and older callers |
| `scripts/sdd/sdd-archive.sh`, `sdd-archive.mjs` | plugin | `active`, `run`, `verify` (is an archive PR mechanical?). Call the `.sh`: it only starts the `.mjs`, which does the work |
| `scripts/sdd/sdd-specs.mjs` | plugin | `pin` (base pins), and the checks that read requirements: `check`, `gate`, `requirements`, `spec-diff` |
| `scripts/sdd/sdd-config.mjs` | plugin | Reads the repo's `sdd` settings from `package.json` (below) |
| `scripts/sdd/sdd-github.mjs` | plugin | GitHub only: posts commit statuses and the main-spec diff comment, when the settings ask. Not installed on Azure DevOps |
| `scripts/sdd/sdd-verdict.sh` | plugin | GitHub only: reads a verdict from a CI log, for `/sdd:archive-pr`. Not installed on Azure DevOps |
| `scripts/sdd/sdd-azure.mjs` | plugin | Azure DevOps: the remote's organization, project and repository, and `/sdd:archive-pr`'s decisions (can this PR be adopted, are its policies met, the pinned completion body). Inert on GitHub |
| `scripts/sdd/sdd-azure-pr.sh`, `sdd-azure-pr.mjs` | plugin | Azure DevOps: `/sdd:archive-pr`'s `find`, `open` and `merge` (verify, then complete pinned and confirm), through `az`. Call the `.sh`: it only starts the `.mjs`, which does the work. Inert on GitHub |
| `scripts/sdd/setup.sh` | plugin | The [install step](#installing-the-pinned-openspec-cli) in one command, for a person, `/sdd:setup`, and `/start-work` (at the default branch's tip only): `npm ci --ignore-scripts --include=dev` unless `node_modules` holds this lock file's install (by SHA-256, recorded at install), and OpenSpec's skills generated on every run, then the state, a line each. A failed step's last lines are shown, quoted. Not a hook |
| `scripts/sdd/bash.mjs` | plugin | Runs the bash script behind the `openspec` and `spec:validate` npm scripts: Git Bash on Windows (npm runs scripts with `cmd.exe` there, where a bare `bash` is missing or WSL's), `bash` elsewhere. `SDD_BASH` names another |
| `scripts/sdd/setup-agent-skills.mjs` | plugin | The install step's second command: generates OpenSpec's skills from the pinned version, for the tools in the settings, with a private copy of your OpenSpec settings, which it never writes. Never an npm lifecycle script |
| `.github/workflows/sdd-checks.yml` | plugin | GitHub: PR checks under `pull_request_target`: runs base-branch code, reads the PR as data (see below) |
| `.azure-pipelines/sdd-checks.yml` | plugin | Azure DevOps, instead of the above: the same checks as a PR build, advisory (see below) |
| `.claude/sdd-workflow.md` | plugin | The flow agents follow, imported from `CLAUDE.md` with `@.claude/sdd-workflow.md`. Only the host's own rules are installed |
| `.claude/sdd-version` | plugin | Plugin version installed |
| `openspec/conventions.md` | repo | Starter spec conventions, created once |
| `docs/decisions/` | repo | MADR README and template, created once if absent |

Every script but the two GitHub-only ones is installed on both hosts; the CI template differs,
and so do the host's own rules in `.claude/sdd-workflow.md`. Plugin-owned files are
overwritten on every run, so keep project rules in `CLAUDE.md`. The installer only ever adds to
the other files:
- `package.json`: the OpenSpec pin, scripts (`openspec`, `spec:validate`, `spec:check`,
  `spec:pin`), `engines.node` (`^22.13.0 || >=23.5.0`: what the pinned OpenSpec's
  dependencies support, without Node 20, which sdd's scripts refuse on Windows),
  `overrides["@fission-ai/openspec"]["cross-spawn"]`
  (`^7.1.1`, past the Windows command- and argument-injection advisories in the 7.0.6 OpenSpec
  pins), and `"sdd": { "host": "azure-devops" }` on Azure DevOps.
  The exceptions to only adding: an npm script still set to the `bash scripts/sdd/...` value sdd
  wrote before 0.4.7 is updated to run through `scripts/sdd/bash.mjs`, a `spec:check` still set to
  a value sdd wrote before 0.5.5 is updated to run `scripts/sdd/check-specs.mjs`, an `engines.node`
  still set to the range sdd wrote before 0.5.13 is updated, and the `prepare` script
  sdd wrote before 0.5.1 (`node scripts/sdd/setup-agent-skills.mjs`, exactly) is removed;
- `.claude/settings.json`: telemetry off, the plugin enabled. The one removal: the SessionStart
  hook sdd added before 0.5.0, which ran the checkout's `scripts/sdd/session-start.sh` (the
  repository's own hooks are kept);
- `.gitignore`: `node_modules`, OpenSpec's generated skills and commands, each only where the
  repository's own `.gitignore` files don't already ignore it (`.git/info/exclude` and a personal
  excludes file don't count);
- `CLAUDE.md`: the import line.

A value the repo already set differently, or a non-object where sdd adds a key, is kept and
reported as a warning. `engines.node` constrains the whole package, not only OpenSpec: npm warns
on another Node version, fails on one with `engine-strict`, and some hosts choose the runtime
from it, so a repository that deploys from this `package.json` should check the range.

Options: `--openspec-version <x.y.z>` (default `1.14.1`), `--host github|azure-devops`,
`--no-ci`, `--no-install`, `--allow-older`. It refuses, changing nothing, when the repository's
`.claude/sdd-version` is newer than the plugin: update the plugin, or pass `--allow-older` to
install the older files on purpose. Without `--host`, the host is `package.json`'s `sdd.host`,
else read from the `origin` remote (`dev.azure.com` or `*.visualstudio.com` is Azure DevOps), else
GitHub;
when origin can't be read, it stops and asks for `--host`.
`sdd.host` is written for an Azure DevOps repository and for any `--host` given, so a later run
keeps it; a `--host` that contradicts it fails: change the setting first. A repository set up
before, now with an Azure Repos origin, is moved to Azure DevOps with a warning, or refused while
it sets GitHub-only settings. An Azure DevOps Server (on-premises) origin isn't supported: it is
set up for GitHub, with a warning. A leftover CI template for the other host is reported too.

**OpenSpec 1.14.1 fails long requirements.** From 1.14.1, `validate --strict` fails any
requirement whose text (above its first scenario) is over 500 characters; 1.14.0 only noted it.
A repository pinned to 1.14.0 can fail wholesale on the bump. `/sdd:init` keeps the repo's pin
and warns: split the long requirements on the old version first, then bump in its own PR.

## Settings

Optional, in the `sdd` field of `package.json`. An unknown key or a wrong type is an error, so
a typo never turns a check off silently. They are always read from the checkout the scripts run
from. On GitHub, CI runs from the base branch, so a PR can't change them for its own checks. On
Azure DevOps, CI runs the PR's own checkout, so a PR's build reads the PR's settings: one more
reason its verdicts are advisory. `/sdd:archive-pr` reads them from the default branch on both.

| Setting | Default | What it does |
|---|---|---|
| `pins` | `true` | Every active change holds `base-pins.json` (below) |
| `changeNames` | `"default"` | `"lowercase"`: change names are `[a-z0-9][a-z0-9-]*` and don't start with a date. The default is `[A-Za-z0-9][A-Za-z0-9._-]*` |
| `tools` | `["claude"]` | Tools OpenSpec generates its skills for (`openspec init --tools`), such as `["claude", "opencode"]`. Gitignore the other tools' generated folders yourself |
| `specDiffComment` | `true` | GitHub only. CI keeps one PR comment showing the main specs as they will read once the PR's changes are archived. On Azure DevOps the diff always goes to the build's summary tab |
| `statuses` | `false` | GitHub only. CI also posts a commit status per check (`sdd/spec-checks`, `sdd/requirements-through-change`, `sdd/main-spec-diff`, `sdd/archive-mechanical`), so branch protection can require each by name |
| `archiveVerdicts` | `[]` | GitHub only. More verdicts `/sdd:archive-pr` must see as `success` before merging, each `{ "workflow": ".github/workflows/<file>.yml", "line": "<verdict name>" }` |
| `autoMerge` | `true` | `false`: `/sdd:archive-pr` stops before merging |
| `host` | `"github"` | `"azure-devops"`: install the Azure Pipelines template, and complete archive PRs through Azure DevOps. `/sdd:init` writes it for an Azure DevOps repository, and for any `--host` given |
| `archiveBypassReviewers` | `false` | Azure DevOps only. `true`: `/sdd:archive-pr` may complete an archive PR it verified past a "Minimum number of reviewers" policy, when that is the only blocking policy not met and no reviewer voted Reject or Waiting for author. Without this setting it never bypasses, and it never approves or votes |

Setting `specDiffComment`, `statuses` or `archiveVerdicts` on Azure DevOps, or
`archiveBypassReviewers` on GitHub, to anything but its default is an error, not a silent
no-op.

## Base pins

OpenSpec's `MODIFIED` replaces a whole requirement. If changes A and B both modify one
requirement, archiving B after A silently drops A's edit, and the archive still looks
mechanical. Pins catch it:

- `npm run spec:pin -- <change>` writes `openspec/changes/<change>/base-pins.json`: for each
  requirement the change's deltas touch, the SHA-256 of its block in the main spec now
  (`MODIFIED`, `REMOVED`, a rename's `FROM`), or `null` (`ADDED`, a rename's `TO`). Blocks are
  read with the pinned OpenSpec CLI's own parser and normalised (CRLF to LF, trailing whitespace
  and repeated blank lines dropped), so the hashes match what timzander.com's `spec:pin` wrote.
- `check-specs.sh` fails when an active change has no pins or they don't cover its deltas.
- On a change PR, `requirements-through-change` fails when a pin doesn't match the base: another
  change edited the requirement first. Merge its text into the delta and re-pin.
- `sdd-archive.sh verify` checks each change's pins against the main spec right before it is
  archived, in archive order, so an archive PR holding both A and B fails on B.

## The CI checks

`sdd-checks` prints one verdict line per check:

| Line | Fails when |
|---|---|
| `spec-checks` | the specs don't validate now, or once every active change is archived, or an active change isn't pinned, or the revision has what `openspec/` can't have (below) |
| `requirements-through-change` | a main spec's requirement is added, edited or removed outside an archive (in an archive PR, in a main spec its archived changes don't touch; the ones they touch are `archive-mechanical`'s; a PR whose base has no `openspec/`, which sets the repository up, may add requirements); an active change on the base is edited (other than ticking its open tasks: `[ ]` to `[x]` in its `tasks.md`, nothing else), or deleted instead of archived; a file in an existing archive folder changes; a main spec has two requirements with one name; a new change's pins are stale; the PR has what `openspec/` can't have (below) |
| `main-spec-diff` | archiving the PR's active changes fails, or the PR has what `openspec/` can't have (below). Otherwise it keeps the PR comment up to date |
| `archive-mechanical` | an archive PR isn't exactly `openspec archive` output on the default branch's tip, or a pin is stale when its change is archived, or that branch has what `openspec/` can't have (below). `not-an-archive-pr` otherwise |

What `openspec/` can't have: a symbolic link or a submodule in it; another spelling of it beside
it, such as `OpenSpec/`, which a disk that ignores case checks out into it, or in it, of a name that
OpenSpec reads there, such as `openspec/Specs/` or `SPEC.md` (a capability called `Archive` is fine,
and so is anything in an archived change); or a malformed commit, with two entries of one name, a
name with a slash, or names out of git's order, which git reads differently from how it checks it
out; or two names that read the same, because one isn't valid UTF-8.

Unfinished tasks never fail a check. A task can be left undone on purpose, and a change is
archived exactly as it merged. They are made visible instead: on a change PR, `main-spec-diff`
prints `- tasks-open: <change>: <n> (<task numbers>)` and lists them in its comment, so a
forgotten tick can still be fixed on the branch; on an archive PR, `archive-mechanical` prints a
`- note:` line per change with any, and `/sdd:archive-pr` copies them into the PR's body. A
forgotten tick found after merge can still be fixed in a PR that only ticks it
(`requirements-through-change` allows that).

The job fails when any check does. On GitHub it works in private repositories: the merge
commit is fetched with the job's token, given to that one `git fetch` as an HTTP header in its
own environment, never stored in `.git/config`.

On Azure DevOps, `.azure-pipelines/sdd-checks.yml` prints the same verdict lines from a PR build
of the PR's merge commit, and puts the main-spec diff on the build's summary tab. It runs only
from a Build Validation policy (Azure Repos ignores YAML PR triggers); its verdicts are advisory,
for the reasons below.

### Public repositories on GitHub

GitHub's default event policy blocks the `pull_request_target` event in public repositories (not
in private or internal ones), and `sdd-checks` runs on `pull_request_target` on purpose, so that
the default branch's code judges the PR. Under that policy every `sdd-checks` run ends in
`startup_failure`, with no jobs and no log. The reason shows only on the run's page ("GitHub
restricts `pull_request_target` on public repositories by default"); the API doesn't give it.

The fix is the owner's: in the repository's **Settings → Actions → Policies**, add a policy that
allows the `pull_request_target` event ([GitHub's
docs](https://gh.io/securely-using-pull_request_target#default-policy-for-pull_request_target)).
No workflow change is needed, and runs succeed from the next PR event on. Don't switch
`sdd-checks` to `pull_request` instead: that runs the PR's own copy of the workflow and scripts,
so a PR could edit its own judge. `/sdd:init` names the policy for a public repository, and
`/sdd:archive-pr` names it when a run ends this way.

## How the CI checks stay trustworthy

The archive check decides whether a PR merges without code review, so a PR must not be able to run
code in it or fake its verdict. On GitHub:

- **Only default-branch code runs.** The workflow checks out the base. The PR's merge commit is
  fetched as data, and only once its second parent is the PR's current head, so a stale merge
  commit is never judged. The settings come from the base too.
- **The token reaches two steps.** The fetch, and the last step that posts statuses and the
  comment. No step that reads the PR's content gets it.
- **The CLI always comes from the trusted checkout.** It is taken from that checkout's
  `node_modules`, never from the PR's tree, and a revision that tracks `node_modules/` fails
  outright.
- **Every check refuses links, other spellings and malformed commits.** A revision (for `verify`,
  the base) with a symbolic link or a submodule under `openspec/` fails before the CLI runs,
  because `openspec archive` writes through a linked capability folder, outside the temporary
  checkout. So does one with an `OpenSpec/`, or two entries named `openspec` (for `verify`, in the
  base or the PR): the files checked out would not be the ones that were checked.
- **Text from the PR can't start a log line.** CLI output and repo paths are quoted (`  | `,
  `- `), with `::` and `##[` broken. Change names must match `[A-Za-z0-9][A-Za-z0-9._-]*` as a
  whole (a name with a line break fails), or the stricter `lowercase` rule. In the comment, PR
  text sits in code spans and fences longer than any run of backticks inside.
- **Every exit path prints a verdict.** `verify` ends with `archive-mechanical: <state>`
  whatever stops it. `verdict` counts only whole lines, and accepts `success` only right after
  the `- compared base` line.
- **`/sdd:archive-pr` checks where a verdict came from.** It accepts only a run of
  `.github/workflows/sdd-checks.yml` on `pull_request_target` for the PR's head, adopts only
  archive PRs from the repository's own branches, and re-runs `verify` itself, with the default
  branch's scripts, before merging.

### Azure DevOps

Azure Pipelines has no `pull_request_target`. A PR build checks out the PR's merge commit and
runs the YAML and scripts in it, so the PR controls what judges it. The pipeline's verdicts are
advisory: a red build is a real failure, a green one proves nothing alone.

| Guarantee | GitHub | Azure DevOps |
|---|---|---|
| Only default-branch code judges a PR in CI | Yes | **No**: the PR's own YAML and scripts run |
| CI catches a hand edit of `openspec/specs/` (`requirements-through-change`) | Yes, can gate merging | Advisory: a PR can disable the check; review is the gate |
| Main-spec diff | A PR comment | The build's summary tab, from the PR's own scripts |
| The archive check `/sdd:archive-pr` relies on | CI's verdict, from a run it checks, plus its own re-run | Its own re-run of `verify` (`sdd-azure-pr.sh merge`), from a clean checkout of the default branch's tip against the PR head. No CI verdict is read |
| A push after the check can't merge unchecked commits | Merge pinned with `--match-head-commit` | Yes, as seen once, by hand: completion names the verified commit as `lastMergeSourceCommit`, and Azure DevOps refused it after a push. The target can't be pinned: completion goes ahead only when the tip and the PR's `lastMergeTargetCommit` are still the verified tip, a few seconds before. The source and target commits that landed are confirmed afterwards, and a mismatch is reported as unverified |
| The CLI that verifies is the pinned one | CI runs `npm ci` on the default branch | Its install record, not its files: `sdd-azure-pr.sh merge` refuses unless npm's record of the install in `node_modules` matches the default branch's lock file both ways, so an OpenSpec a PR branch's `npm ci` installed doesn't verify. Code that rewrote `node_modules` in place (an install script, a PR's script run in that checkout) isn't caught |
| A PR from a fork, or from another repository, is never adopted | Yes | Yes (`forkSource`, and the PR's repository and project) |
| A merge without code review | Allowed for a verified archive PR; branch protection that requires an approval still applies | A minimum-reviewer policy stops it, unless `archiveBypassReviewers` is set and that is the only unmet blocking policy. The bypass then skips every policy at the moment of completion: it is judged on a fresh read right before, and anything that changes in the seconds between is bypassed too |
| A reviewer's vote against is respected | n/a | Yes: no completion, bypass or not, goes past a Reject or Waiting-for-author vote, or a required reviewer who hasn't approved |
| The merge strategy is one the repository allows | n/a | Yes: read from the branch's "Require a merge strategy" policies, squash first (one commit, so the branch's unverified intermediate commits stay out of the history, unless the policies forbid squash), and never a rebase of a branch with a merge commit, which could land something other than what was verified; the source branch is deleted when it is an `archive/` branch |
| Text from the PR can't forge a log line | `::` and `##[` broken | Not in CI: the PR runs its own scripts, so it can print any `##vso[` command. sdd's scripts break `##vso[` in text they quote, which guards only against text that isn't hostile |

No automated test can call Azure DevOps, so these rest on one run by hand against a real
repository, in December 2026, and Microsoft's REST reference doesn't promise them. A completion
naming a `lastMergeSourceCommit` other than the source branch's head was refused
(`GitPullRequestStaleException`); the confirmation after completing would catch it if one weren't.
`lastMergeTargetCommit` named the default branch's commit that the PR's merge was last computed
against, and Azure DevOps didn't recompute it when only that branch moved, only after a push to
the PR. So a PR that is behind the default branch ends `behind` at once. One that isn't behind
waits for the recompute, and ends `timeout` if it doesn't come; it never completes against a
target other than the verified tip without the confirmation reporting it. Of the policy
evaluation states `az repos pr policy list` prints, only a reviewer count still `queued` was seen.

**Default-branch code against a PR's content, in a pipeline.** Within one repository, no: the
Build Validation build takes its YAML from the PR's merge commit, and checking out the default
branch as a second repository resource doesn't help, because the PR can edit the step that would
run it. A pipeline whose YAML lives in another repository the PR's author can't write to, which
checks out this repository's default branch and runs its scripts against the PR's merge commit,
could give a trustworthy verdict. It is untested here, and it costs a second repository, a
pipeline definition outside this repository's control, and a way for `/sdd:archive-pr` to tell
that pipeline's runs from any other. The local re-run already gives the archive gate without
it, so sdd doesn't ship one.

## Upgrading to 0.5.19

Update the plugin (`/plugin update sdd`). `/sdd:setup` runs from the plugin, so its new rules hold at
once. Re-running `/sdd:init` updates what `.claude/sdd-workflow.md` and the comment in
`scripts/sdd/setup.sh` say about installing by hand, and `.claude/sdd-version`. What changes
([above](#installing-the-pinned-openspec-cli) has the whole rule):

- **`/sdd:setup` refuses more of what a branch in the main checkout could change** for a worktree
  inside it: a `package.json` there that names a node or an npm, a committed `node_modules`, more of
  the version managers' files (`mise.lock`, `.miserc.toml`, `.prototools.<env>` and others), and a
  repository above that git can't read. A worktree outside that folder settles all of these. Checking
  out the up-to-date default branch there settles what differs from it.
- **More files count in the checkout itself, too**: an ignored `mise.local.lock` or
  `.prototools.<env>`, say, now leaves setup to a person.
- **A version manager's or corepack's file that may name other files is refused, even when it is the
  default branch's.** Plain versions, mise's tasks and a short list of settings pass. A repository
  whose `mise.toml` has anything else, such as `[env]`, `[hooks]`, `[plugins]`, `[alias]`, `include`, a
  `path:` version, a tool's `postinstall` or a setting that isn't on the list, now always gets
  `left-to-person`, with the number of the line. So does `volta.extends` in `package.json`. Move that
  part to a file of your own in your home folder, or keep installing by hand.

## Upgrading to 0.5.18

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`, and adds `scripts/sdd/openspec.mjs`. What
changes, mostly for `/sdd:archive-pr` on Azure DevOps, from a security review of its merge:

- **A branch with a merge commit is never completed by a rebase.** A rebase drops merge commits, so
  a file that only such a commit removed could land although `verify` never saw it. This matters
  only where the branch's policies allow neither squash nor a no-fast-forward merge. There, make the
  archive again on a new branch when it is behind, instead of merging the default branch into it.
- **Killing `sdd-azure-pr.sh` stops the run.** Since 0.5.12, node went on alone, and could still
  complete the PR. A `verify` that is running ends first, and so does a completion that is already
  being sent.
- **An `az` or `git` call that hangs is ended,** with all it started, after 300 seconds
  (`SDD_AZ_WAIT_CALL`), and by a signal within a few seconds. Only that limit ends a completion that
  is being sent, and the run then says that the PR may have merged. In `verify`, each step, git's
  included, is ended after 10 minutes, and a signal waits for the step.
- **`az` and `git` can't ask anything in the terminal** during `/sdd:archive-pr`: a password or an
  SSH passphrase. They fail instead, so sign in first, or use a credential helper or an SSH agent.
- **The OpenSpec CLI gets only the variables it needs.** Every script of sdd's that runs it passes a
  short list (`PATH`, `HOME`, the locale, `NODE_OPTIONS`, `OPENSPEC_*`, ...), so tokens and passwords
  stay out, whatever they are called. Before, only GitHub's tokens were left out, and
  `npm run openspec` passed everything. sdd's own scripts, which also load OpenSpec's parser, and
  git still have the environment, without GitHub's tokens in git's: it may need a credential to fetch.

## Upgrading to 0.5.17

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `.claude/sdd-workflow.md`, `scripts/sdd/` and `.claude/sdd-version`. Until that PR has
merged, `/sdd:setup` leaves its branch to a person, since `scripts/sdd/` differs there. Until a
repository has the new workflow doc, its old rule (a person installs) holds, and `/sdd:setup` asks
first. What changes:

- **`/sdd:setup` sets a checkout up without asking, when that is safe.** Until now only
  `/start-work` did, in a checkout exactly at the default branch's tip; a worktree made another way,
  or with a commit of its own, had no OpenSpec until a person installed it. The new rule compares
  the files that decide what runs, not the commit
  ([above](#installing-the-pinned-openspec-cli)). Anything else is still a person's decision.
- The session hook's line about a missing install, and the sdd scripts' errors about one, name
  `/sdd:setup`. The hook still only reports.
- **`/sdd:init` adds `scripts/sdd/*.sh text eol=lf` to `.gitattributes`** where the repository's own
  rules don't already give those files Unix line endings. Without it, Git for Windows checks them
  out with Windows ones, and `/sdd:setup` refuses them. A clone made before the rule keeps its
  Windows line endings until those files are checked out again; `/sdd:setup` says how.

## Upgrading to 0.5.16

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes, mostly for `/sdd:archive-pr` on
Azure DevOps:

- **A run that is killed or crashes says what it had sent.** `sdd-azure-pr.sh` says that a PR may
  have merged, or may be open, only when `az` had been started to send that request, whatever status
  node ended with, and not when `az` wasn't signed in. It also deletes the run's scratch files, and
  its `refs/sdd/` ref unless the completion was being sent. On Windows, a signal now lets the script
  end by itself instead of killing node.
- **Fewer wrong "refused" answers.** Only an answer that Azure DevOps itself gives with a refusing
  status counts as a refusal. After a timeout or a gateway error, the PR may have merged.
- **An `az` that is a link into the repository is never run.** Until now only its folder was checked.
- **The waits include the time `az` takes,** so `SDD_AZ_WAIT_*` are close to the real limits.
- **A `--message` that starts with `--` works.**
- **`/sdd:init` refuses to put older files over newer ones,** as an outdated plugin would. It changes
  nothing and asks for the plugin to be updated; `--allow-older` goes back on purpose.
- **`setup.sh` without node** no longer warns that the active changes couldn't be read as well.

## Upgrading to 0.5.15

Update the plugin (`/plugin update sdd`). Only the `/sdd:spec-review` skill changes, so nothing in
a repository does; `/sdd:init` only records the version. The skill no longer pre-approves `git log`, `git diff` and `git show`,
because such a grant also covers flags that write files (`--output`) or read outside the
repository (`--no-index`). Your own permission settings now decide.

## Upgrading to 0.5.14

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes:

- **A git that Node can't start is no longer read as "no origin remote".** On Windows, when the
  only `git` on `PATH` is a shell script, `/sdd:init` set an Azure DevOps repository up for
  GitHub. It now stops, changes nothing, and asks for `--host`.
- **`setup.sh` names the active changes it could read,** also when another one (a folder whose
  name isn't a valid change name, say) made the list fail.

## Upgrading to 0.5.13

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/`, `engines.node` in `package.json` and `package-lock.json`, and
`.claude/sdd-version`. What changes:

- **sdd no longer supports Node 20.** `engines.node` is now `^22.13.0 || >=23.5.0`. `/sdd:init`
  updates the range sdd wrote, and keeps one of your own with a warning. Node 20 has had no
  security fixes since April 2026.
- **Check what else reads `engines.node` before you merge:** it describes the whole repository, not
  only sdd. With npm's `engine-strict` setting, `npm ci` fails on Node 20 on every system once the
  range is updated; without it, npm only warns. Some hosting services pick their Node version
  from this field.
- **On Windows, sdd's scripts refuse Node 20.** They start git by name, and tell Windows not to look
  for it in the current folder. Node 20 ignores that, so a `git.exe` committed to the repository
  ran in place of the installed git. `sdd-archive`, `check-specs`, `sdd-specs`, `sdd-azure` and
  `sdd-azure-pr` now stop before they run git, and name the versions to use. On macOS and Linux
  the scripts still run on Node 20.
- **`/sdd:init` checks its own Node first.** It changes nothing on one the scripts refuse, and warns
  on one that is only outside the range. It also stops, instead of assuming GitHub, when it
  can't tell which host the origin remote is on.
- **`setup.sh` says when it can't tell which changes are active,** and why. It used to say nothing.
- **Not covered:** `npm run` puts the repository's `node_modules/.bin` first on `PATH`, so a
  `git.exe` in that folder still runs, on any Node version.

## Upgrading to 0.5.12

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes, on Azure DevOps only:

- **`sdd-azure-pr.sh` is faster on Windows.** The work is now in
  `scripts/sdd/sdd-azure-pr.mjs`, which `/sdd:init` adds, and `sdd-azure-pr.sh` only starts it.
  On one Windows laptop with endpoint security, a `merge` against a stand-in for `az` went from
  34-72 seconds to 19-30. The commands and the states are the same; the next points
  are what differs, besides the wording of a few errors and a shorter usage text.
- **The last reads before completing run at the same time**: the PR, its policies and the branch's
  policy configurations. The default branch's tip and the PR's branch are read from git after them.
- **On Windows, `az` is started without its launcher script**: the `python.exe` that Azure CLI's
  installer puts next to it runs directly, as the launcher does, and in UTF-8 mode: a project or
  repository with a non-ASCII name was refused there. Another kind of install is still run through
  Git Bash. An `az` that is installed but can't be started is said to be that, not missing.
- **An `az` in the repository, or in a `node_modules/.bin`, is never run,** on any system, nor one
  in a folder that `PATH` names relative to the current one.
- **A `git status` that fails** ends `failed`, with git's reason; it used to read as a clean
  checkout.
- **A signal** ends a merge `failed` once the program running at that moment has ended. On Windows
  only Ctrl+C is handled so: another signal stops the merge at once, and the output says to check
  the PR.
- **A run that fails after it sent the completion** says that the PR may have merged, unless Azure
  DevOps refused it. A lost connection used to read as a refusal. `open` says the same of the PR
  it was opening.
- **A PR that is behind the default branch** ends `behind` at once, saying to merge the default branch
  into it. Azure DevOps doesn't recompute such a PR's merge by itself, so `merge` waited two
  minutes for that and ended `timeout`.

## Upgrading to 0.5.11

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/`, the `sdd-checks` workflow or pipeline and `.claude/sdd-version`. What
changes:

- **`setup.sh` brings missing OpenSpec skills back.** It generated them only right after an install,
  so when generating failed, or the skills were deleted later, every later run did nothing and said
  nothing. It now generates them on every run, and says so when that fails or is skipped (in CI).
  A run with nothing to install takes some seconds longer (6 to 8 on a Windows laptop), so a
  SessionStart hook of the repository's own that runs `setup.sh` costs that at every session start.
- **Generating skills no longer depends on what is left on disk, or writes your OpenSpec
  settings.** Where those name no profile, `openspec init` saved one made from the skills it found,
  so after some were deleted it left them out for good, in every repository on the machine.
  `setup-agent-skills.mjs` now gives OpenSpec a private copy of your settings, with the core profile
  where they name none. A narrowed profile saved earlier is still yours, and is kept: if skills or
  commands stay missing, run `bash scripts/sdd/openspec.sh config profile core` and
  `bash scripts/sdd/openspec.sh config set delivery both`, then `bash scripts/sdd/setup.sh`.
  `setup.sh` warns, naming what is left out, for as long as your settings leave out part of the core
  profile, also when you chose that yourself.
- **Every `setup.sh` run can change tracked files once.** `openspec init` creates
  `openspec/config.yaml`, and a `.gitkeep` in an empty `openspec/specs/` or
  `openspec/changes/archive/`, when they are missing. It also removes what old OpenSpec versions
  left: blocks between `OPENSPEC:START` and `OPENSPEC:END` markers in files such as `CLAUDE.md`,
  `openspec/AGENTS.md` and old command files. It did so only after an install before. Commit those
  changes once and later runs leave the checkout clean.
- **`setup.sh` warns when `package-lock.json` doesn't pin OpenSpec,** and installs nothing. It said
  that it had installed it, and ran `npm ci` again every time.
- **`setup.sh` reinstalls when something else changed `node_modules`,** such as `npm install` on
  another branch. The first run after the upgrade installs once more.
- **`setup.sh` writes no log file.** Without `mktemp` it used a guessable name in the shared
  temporary folder.
- **On Windows, npm scripts never run a `bash.exe` from the repository, or from any
  `node_modules/.bin`.** npm puts that folder on `PATH`, for the repository and every folder above
  it, and `bash.mjs` looked there too. `SDD_BASH` still names any bash you choose.
- **CI installs with `npm ci --ignore-scripts --include=dev`,** the documented install step, on both
  hosts. With `NODE_ENV=production` set, npm left OpenSpec out and the checks failed.
- **The Azure Pipelines template checks the whole commit id it is given,** not one line of it, and
  no reason it prints can hold a logging command.
- **`sdd-azure-pr.sh` and `/sdd:archive-pr` say that completing deletes only an `archive/` branch,**
  as it has since 0.5.2.

## Upgrading to 0.5.10

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. If you are on 0.5.9, do it before you archive
again. What changes:

- **A file name can no longer decide `verify`'s verdict.** 0.5.9 took the first line that git
  printed with an object id as the reproduced `openspec/`, its warnings included. With a folder on
  the base whose name has line breaks and an id between them, and a `.gitattributes` in it that git
  warns about, an archive PR with any content under `openspec/` could pass. Such a folder has to be
  merged first, and Windows can't check one out. Only git's answer is read now. 0.5.8 and earlier
  don't have this fault.
- **Every check refuses a control character in a name under `openspec/`,** such as a line break or
  a tab. Rename such a file first, in a PR of its own.

## Upgrading to 0.5.9

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes:

- **The archive gate refuses links under `openspec/`.** When the base has a symbolic link or a
  submodule there, `sdd-archive verify` fails and lists them, and `sdd-archive run` stops before
  it archives, for an untracked link too. With a capability folder committed as a link,
  `openspec archive` wrote where the link points, outside the checkout, and `verify` could still
  pass. Replace such a link with the files it points to, in a PR of its own.
  `requirements-through-change` reports their requirements as added without a change, so where that
  check is required, the repository's owner has to let that one PR through.
- **Every check refuses another spelling of `openspec/`,** such as `OpenSpec/`, whatever is in it:
  a disk that ignores case checks it out into `openspec/`, where a PR could add a main spec that no
  check saw. The same goes for other spellings in it of the names OpenSpec reads, such as
  `openspec/Specs/nav/spec.md` or `openspec/specs/nav/SPEC.md`. If your repository has one, rename it
  first, in a PR of its own; as with links, `requirements-through-change` reports its requirements as
  added without a change.
- **Every check refuses a malformed commit,** whose top folder has two entries named `openspec`,
  one named by a whole path (`openspec/specs/nav/spec.md`), or its names out of git's order. Git
  never writes one, but it can be made by hand, and not every server refuses it. `verify` compared
  the first of two entries and passed, where a checkout got the files of the last. Out of order, git
  found no `openspec/` at all: a main spec, a link or an archive in it went unseen. (`verify` still
  answers `not-an-archive-pr` for one that archives nothing; the other checks refuse it.)
- **`GIT_DIR` and `GIT_WORK_TREE` no longer mislead the checks.** With `GIT_WORK_TREE` set, alone or
  with `GIT_DIR` (by an alias for a bare repository, say), `verify` compared your own checkout with
  itself, so it passed an altered archive, and `check-specs` read the active changes of your work
  tree instead of the revision's. `verify`, `check-specs`, `sdd-specs.mjs` and `sdd-azure-pr.sh` now
  always use the repository of the folder they are given. CI sets neither variable. A bare
  repository reached only through `GIT_DIR` is now an error (exit 3): give them a checkout. So is
  one that another user owns, which `GIT_DIR` let git open: add it to git's `safe.directory`.
- **These local git settings no longer change a verdict.** `verify` passed an altered archive when a
  `refs/replace/` entry showed another commit in its place. It passed one that applied nothing with
  `core.ignoreStat` on, and one that a clean filter in your own clone (bound in
  `.git/info/attributes`, say) made look the same. An fsmonitor hook could fail a faithful one. All
  four are now ignored, and `check-specs` ignores them too: also a filter that git's config includes
  only for linked worktrees, and one that `GIT_CONFIG` hides from `git config`. No hook from
  git's hooks folder runs while they check files out or stage them. With `core.worktree` set and
  `extensions.worktreeConfig` on, git in the temporary checkout would read yours, so both stop with
  that reason (exit 3). Settings for line endings and file modes (`core.autocrlf`, `core.fileMode`)
  still apply: they can make `verify` refuse a faithful archive in your clone that passes in CI.
  With `core.autocrlf` on and specs that were committed with CRLF, it can also pass one that differs
  from a faithful archive in line endings only; CI refuses that one.
- **`check-specs --worktree` sees the edits it missed:** to files that git was told to take as
  unchanged, by `core.ignoreStat` or `git update-index --assume-unchanged`, deleted ones included;
  to files marked `--skip-worktree` that are on disk; and of the same size, made within a second of
  `git add`.
- **A very large PR gets its verdict.** With well over 100,000 files changed, `verify` stopped with
  an internal error (exit 3). It now lists them and fails (exit 1).
- **Scripts of different versions are this checkout's problem, not the PR's.** When the pin gate
  can't start, `verify` now says so and exits 3. It used to exit 1, as for an altered archive.
- **A sparse checkout is checked whole.** From one without `openspec/specs/`, `check-specs` passed
  an invalid spec, `verify` refused a faithful archive, and `sdd-specs.mjs spec-diff` couldn't
  archive a change that modifies a requirement.

## Upgrading to 0.5.8

Update the plugin (`/plugin update sdd`). Only the plugin's texts change, so nothing in a
repository does; `/sdd:init` only records the version. What changes:

- **Public GitHub repositories need an Actions policy for `sdd-checks`.** GitHub's default policy
  blocks `pull_request_target` in public repositories, so `sdd-checks` ends in `startup_failure`
  with no jobs. The README explains it ([Public repositories on
  GitHub](#public-repositories-on-github)), `/sdd:init` tells the owner of a public repository,
  and `/sdd:archive-pr` names it as the likely cause and asks the owner for a go-ahead instead of
  reporting `verdict=none` without a reason. If your public repository's `sdd-checks` runs end
  this way, allow `pull_request_target` in **Settings → Actions → Policies**.

## Upgrading to 0.5.7

Update the plugin (`/plugin update sdd`). Only the session hook changes, and it ships with the
plugin, so nothing in a repository does; `/sdd:init` only records the version. What changes:

- **Sessions start faster on Windows.** Git Bash starts each process slowly, and the session hook
  started 28 of them. It now starts 4: Node for the install check, `git ls-files`, `head` and
  `grep`. On one busy Windows laptop with endpoint security it went from 10-18 seconds, at times
  past the hook's 15-second limit, to 3-4. The report is the same, except that learning mode is
  no longer seen in a `CLAUDE.md` saved as UTF-16, and text after a NUL byte in
  `.claude/sdd-version` is ignored.

## Upgrading to 0.5.6

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes:

- **`check-specs` refuses a revision with a symbolic link or a submodule under `openspec/`.**
  With `openspec/specs/<capability>` committed as a link, `openspec archive` (1.14.1) wrote
  `spec.md` where the link points, outside the temporary checkout, and the check passed. Such a
  revision now fails before the CLI runs, and each link is listed. The requirements check and the
  main specs' diff already refused them. If your repository has such a link, replace it with the
  files it points to.

## Upgrading to 0.5.5

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
What changes:

- **`check-specs` is about four times faster on Windows.** The work is now in
  `scripts/sdd/check-specs.mjs`, which `/sdd:init` adds: on one Windows laptop with endpoint
  security, checking a valid change went from 13.5 seconds to 3.2. Run it as `node
  scripts/sdd/check-specs.mjs`. `check-specs.sh` takes the same arguments and only starts it, so
  CI and anything else that calls it needs no change. The checks and their verdict lines are the
  same; the next points are what differs.
- **The `spec:check` npm script** runs `check-specs.mjs` directly. `/sdd:init` updates the values
  sdd wrote; a value of your own is kept, with a warning.
- **It explains more, and passes less.** When git fails, the reason is followed by git's own
  words. A commit whose files git can't list is exit 3; it used to read as one without
  `node_modules/`. A pin check that ends without a verdict is a failure.
- **A signal** exits with 128 plus its number once the temporary checkout is removed, and prints
  no verdict. Not on Windows, where only Ctrl+C reaches it.
- **Its child processes** don't get `GITHUB_TOKEN` or `GH_TOKEN`, and don't download LFS files.
- **A permission rule** that names `bash scripts/sdd/check-specs.sh` doesn't cover `node
  scripts/sdd/check-specs.mjs`, which the workflow doc and `/sdd:spec-fix` now use.

## Upgrading to 0.5.3

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/` and `.claude/sdd-version`. What changes:

- **`sdd-archive.sh` is much faster on Windows.** Git Bash starts each process slowly, and
  `verify` started over 70. The work is now in `scripts/sdd/sdd-archive.mjs`, which `/sdd:init`
  adds, and `sdd-archive.sh` only starts it: on one Windows laptop with endpoint security,
  `verify` went from 17-20 seconds to 3-4. `/sdd:archive-pr`, `check-specs.sh` and
  `sdd-azure-pr.sh merge` use it, so they gain too. The commands and verdict lines are the same,
  so CI and anything else that calls `sdd-archive.sh` needs no change.
- **`verify` refuses two things it let through.** A submodule moved in the archive PR counts as a
  change outside `openspec/` even when `.gitmodules` or the git settings hide it from `git diff`.
  And when git can't list a commit's folders, `verify` fails with that reason; it used to read the
  failure as no folders, which could end in `not-an-archive-pr`.
- **`verify` accepts a faithful archive with a non-ASCII file name under `openspec/`.** It used to
  report that file as changed outside `openspec/`.
- **Exit 3 (this checkout failed) instead of 1 (the PR failed)** when the OpenSpec CLI can't start
  or is stopped during `verify`, or takes over 10 minutes. `verify` also needs Node for a PR that
  isn't an archive PR.
- **A signal** takes effect once the process running at that moment ends, so that `verify` always
  removes its scratch checkout.
- **Smaller differences.** A usage error prints a short usage text, and an empty `-C ''` is one. An
  invalid change name with characters beyond printable ASCII is shown as JSON (`"日"`, `"a\nb"`).
  The git and OpenSpec processes it starts don't get `GITHUB_TOKEN` or `GH_TOKEN`, and don't
  download LFS files. On Windows, `sdd-archive.mjs`, `sdd-specs.mjs` and `sdd-azure.mjs` don't run
  a `git.exe` from the current folder, except on Node 20 (fixed in 0.5.13).

## Upgrading to 0.5.2

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.
It updates `scripts/sdd/`, `.claude/sdd-workflow.md`, the CI template and `.claude/sdd-version`;
`package.json` doesn't change. What changes:

- **`scripts/sdd/session-start.sh` is now `scripts/sdd/setup.sh`.** It was never a hook. `/sdd:init`
  removes the old file while it still carries sdd's header, and `/start-work` runs `setup.sh`,
  or `session-start.sh` in a repository not re-initialized yet. A SessionStart hook of the
  repository's own that runs the old file keeps it, with a warning: point the hook at the new
  one, then delete the old file.
- **`setup.sh` decides by the lock file's content, not file times.** It records the SHA-256 of the
  `package-lock.json` it installed (`node_modules/.sdd-lock-sha256`) and reinstalls when that
  changes, so the first run after the upgrade installs once more. A failed `npm ci` or skill
  setup now shows its last lines, quoted, instead of only saying it failed.
- **GitHub-only scripts aren't installed on Azure DevOps.** `sdd-github.mjs` and the new
  `sdd-verdict.sh` (the `verdict` command, moved out of `sdd-archive.sh`) are installed on
  GitHub only; on Azure DevOps `/sdd:init` removes an `sdd-github.mjs` an earlier version
  installed, and its `sdd-verdict.sh` after a move from GitHub. On GitHub, `/sdd:archive-pr` reads
  CI logs with `bash scripts/sdd/sdd-verdict.sh`, or `sdd-archive.sh verdict` where the scripts
  predate 0.5.2.
- **`/sdd:init` adds a `.gitignore` line only where the repository's own `.gitignore` files don't
  already ignore what it covers**, so a repository with `node_modules/` or `.claude/*` of its own
  gets no duplicate or redundant line. Lines an earlier version added stay: delete any the
  repository's own rules already cover.
- **`requirements-through-change` in an archive PR** compares every main spec the archived
  changes don't touch, so an archive PR that also edits another spec by hand fails it (the specs
  the archives touch are `archive-mechanical`'s to check, as before). A PR whose base has no
  `openspec/`, the one that sets the repository up, may seed main specs with what the code
  already does.
- **Archive PRs on Azure DevOps come from `archive/` branches only.** `/sdd:archive-pr` no longer
  adopts a PR from another branch because its title starts with "Archive", and completing an
  archive PR deletes its source branch only when that is an `archive/` branch.
- **Smaller fixes.** `sdd-archive.sh verify` cleans up its scratch checkout through a function, so
  a quote in a path can't break the cleanup or run as code, and takes an archive folder only
  with a real calendar date (not `9999-99-99-`). The scratch checkout in `sdd-specs.mjs spec-diff`
  removes only its own worktree registration, never every stale one in the repository.
  `check-specs.sh` breaks workflow commands in the `sdd-specs` error lines it forwards. With
  `GIT_INDEX_FILE` set, as a pre-commit hook sets it, `check-specs.sh` reads that index for
  `--worktree` and neither script writes it. `sdd-azure-pr.sh merge` names the kept ref however
  the run stops after the completion was sent. The Azure Pipelines template prints its failure
  verdict lines from one place.

## Upgrading to 0.5.1

Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR,
lock file included. It updates `scripts/sdd/`, `.claude/sdd-workflow.md` and
`.claude/sdd-version`, and changes `package.json` in three places (the `cross-spawn` override,
the `prepare` removal, `engines.node`). With `--no-install`, also regenerate the lock with
`npm install --package-lock-only --ignore-scripts` (it installs nothing and runs no scripts).
What changes:

- **`cross-spawn` is overridden to `^7.1.1` under OpenSpec**
  (`"overrides": { "@fission-ai/openspec": { "cross-spawn": "^7.1.1" } }`). OpenSpec 1.14.1 pins
  `cross-spawn` 7.0.6, which has three Windows command- and argument-injection advisories, one
  critical (GHSA-ghv9-86vm-4v8m, GHSA-m6qr-m48x-3xhh, GHSA-w3gc-668g-rf8f), fixed in 7.1.1.
  `npm audit` on a lock generated with the override finds no vulnerabilities, and the real
  OpenSpec 1.14.1 passes the `real-cli` tests on `cross-spawn` 7.1.2. It is an override, not an
  OpenSpec bump, because sdd's scripts read OpenSpec's `dist/` files, which npm's own fix
  (OpenSpec 2.4.1, a major version) may move. It is scoped to OpenSpec: a global override fails
  with EOVERRIDE in a repository that depends on `cross-spawn` itself, and would move every other
  dependency's copy too. A lock written before the override still gives OpenSpec 7.0.6, and
  `npm ci` refuses it as out of sync, so `/sdd:init` warns about any `cross-spawn` the override
  replaces anywhere under OpenSpec in `npm-shrinkwrap.json` or `package-lock.json` (and about a
  lock it can't read or a lockfileVersion 1 lock) until the lock is regenerated. A repository's
  own value for the override is kept, with a warning. `overrides` needs npm 8.3 or later.
- **No `prepare` script.** The one sdd wrote (`node scripts/sdd/setup-agent-skills.mjs`) ran the
  OpenSpec CLI on every plain `npm install`, against the rule that installing is a person's
  decision. `/sdd:init` removes exactly that value (`removed scripts.prepare`), and warns about a
  repository's own `prepare` that still runs the skill setup. The install step runs it itself.
- **`engines.node` is `^20.19.0 || ^22.13.0 || >=23.5.0`,** which the pinned OpenSpec's
  `@inquirer/*` dependencies need. It is added, or kept with a warning when the repository sets
  another value.
- **`.claude/sdd-workflow.md` has only the host's own rules.** The GitHub-only rules (check
  verdicts from the job log, CI checking a PR with the default branch's tools, preview-branch
  prototypes) are left out on Azure DevOps, and the Azure DevOps rule is left out on GitHub.
- **One archive rule.** An archive PR needs no code review once it is verified mechanical; the
  repository's own branch protection and policies still apply, required approvals included,
  unless `archiveBypassReviewers` lets an Azure DevOps archive PR complete past a
  minimum-reviewer count. The workflow doc, `sdd-archive.sh`, `/sdd:archive-pr`, the CI
  workflow and this README now all say that.
- **The "OpenSpec is not installed" errors point to `.claude/sdd-workflow.md`,** which an
  installed repository has, instead of this README, and name `.npmrc` only as "any `.npmrc`".
- **`check-specs.sh --worktree` in a linked worktree on Windows** checks tracked files under an
  ignored path again. Git names a linked worktree's index with an absolute `C:/...` path there,
  which the script read as relative, so its throwaway index started empty and those files
  dropped out of the check.
- **`check-specs.sh` runs none of the repository's git hooks** on the checkout it makes, as
  `sdd-archive.sh` and `sdd-specs.mjs` already did (`-c core.hooksPath=/dev/null`), and no
  fsmonitor command (`-c core.fsmonitor=false`) there or on its working-tree snapshot.
- **`setup-agent-skills.mjs` skips under Azure Pipelines**, which sets `TF_BUILD` rather than
  `CI`. Either set to anything but empty, `false` (in any case, so `CI=False` no longer skips) or
  `0` skips it, with a `setup-agent-skills: skipped:` line that `/sdd:init` passes on.
- **Every git call given a revision from a variable ends git's options first**
  (`--end-of-options`), so a value starting with `-` is never read as an option. Each revision was
  already verified with `rev-parse --verify` before it was used; this is defense in depth. It
  needs git 2.30 or later, and `/sdd:init` warns about an older git.
- **`.claude/sdd-workflow.md` says where these scripts are tested**: `plugins/sdd/scripts/test_sdd.sh`
  in TimZander/claude, at the version in `.claude/sdd-version`.

## Upgrading to 0.5.0

Update the plugin (`/plugin update sdd`; cloud sessions' setup does it for you), then re-run
`/sdd:init` in each repository, on a branch, and merge its PR. What changes:

- **The session hook moves into the plugin, and only reports.** Before 0.5.0, `/sdd:init` added a
  SessionStart hook to the repository's `.claude/settings.json` that ran the checkout's
  `scripts/sdd/session-start.sh`, which ran `npm ci` from the checkout's lock file and then the
  OpenSpec it installed. Opening Claude Code in a checkout of an unreviewed branch (a PR worktree
  for `/deep-review pr <n>`, say) ran that branch's code on your machine, with your credentials,
  before anyone read it. `--ignore-scripts` never prevented that. The plugin's own hook
  ([above](#the-session-hook)) reads files and runs nothing from the checkout, and prints
  nothing outside a spec-driven repository. Re-running `/sdd:init` removes the exact hook sdd
  wrote from `.claude/settings.json`; any other SessionStart command that runs
  `scripts/sdd/session-start.sh` is the repository's own, kept with a warning.
- **Installing is a person's decision** ([above](#installing-the-pinned-openspec-cli)). A new
  worktree, a cloud session, or a lock file that changed has no OpenSpec until someone installs
  it; the `sdd:` line says so. `/start-work` still runs `scripts/sdd/session-start.sh` in a
  checkout at the default branch's tip with nothing changed. `/sdd:init`'s own install is now
  `npm install --ignore-scripts --include=dev` and then the skill setup.
- **No sdd text tells the agent to run a plain `npm install` or `npm ci`.** The "OpenSpec is not
  installed" errors of `openspec.sh`, `check-specs.sh`, `sdd-archive.sh` and `sdd-specs.mjs` give
  the install step as a person's decision; a missing lock file is created with
  `npm install --package-lock-only --ignore-scripts`, which installs nothing.
- **No `sdd:` line tells the agent to run `/sdd:archive-pr`.** The hook and
  `scripts/sdd/session-start.sh` name the active changes; the workflow's "Start clean" step still
  says what to do about them.
- `.claude/sdd-workflow.md`, `scripts/sdd/session-start.sh` and `scripts/sdd/setup-agent-skills.mjs`
  describe the install step, and no longer say `--ignore-scripts` makes an unreviewed lock file
  safe.

Until a repository's re-init PR merges, its `.claude/settings.json` still carries the old hook, so
a session there runs both, and the old one still runs the checkout's script. A branch cut before
that merge keeps the old hook too, until it is updated from the default branch. While both run
(in parallel), the old hook's `npm ci` rebuilds `node_modules` as the new one reads it, so the new
one can report OpenSpec missing or not installed from the lock in a checkout that is installed.

## Upgrading to 0.4.11

Update the plugin (`/plugin update sdd`; cloud sessions' setup does it for you). Nothing in a
repository needs re-running: 0.4.11 makes `sdd-specs.mjs` check its whole command line before it
reads `package.json` or looks for the repository, and exit 2 with only the usage text when it is
wrong, wherever it runs. What changes:

- An unknown command, a missing or empty required option, or the wrong number of arguments to
  `pin`, `check`, `requirements` or `spec-diff`, run outside a git checkout (or with `-C` naming a
  directory outside one), used to exit 3, and `check`, `requirements` and `spec-diff` printed a
  `<verdict>: failure` line. `gate` never looked for the repository, so it already exited 2.
- The same mistakes, for any command, with an invalid `sdd` setting in `package.json`, used to
  exit 3 with the setting's error.
- `pin ''` (an empty change name) used to fail later, with exit 1 or 3.
- An option the command doesn't take, such as `-C` on `gate` (which ignored it) or `--rev` on
  `pin`, used to be ignored.

A valid command line behaves as before.
`/sdd:init` copies the new version into `scripts/sdd/` the next time it runs; the old one keeps
working until then.

## Upgrading to 0.4.10

Update the plugin (`/plugin update sdd`; cloud sessions' setup does it for you). Nothing in a
repository needs re-running, and nothing sdd does changes: 0.4.10 gives `sdd-azure.mjs` and
`sdd-config.mjs` a `run(args, io)` function so the plugin's own unit tests can drive them
in-process. They take the same arguments, print the same lines and exit with the same codes.
`/sdd:init` copies the new versions into `scripts/sdd/` the next time it runs; the old ones keep
working until then.

## Upgrading to 0.4.9

Update the plugin, then re-run `/sdd:init` in each repository to install 0.4.9's
`.claude/sdd-workflow.md`. Its "Unticked tasks don't block" rule no longer says CI always lists a
change PR's open tasks: where nothing runs `sdd-checks` (an Azure DevOps repository whose
pipeline isn't wired up), the agent reads the change's `tasks.md` itself before opening the PR.

## Upgrading to 0.4.8

Update the plugin (`/plugin update sdd`; cloud sessions' setup does it for you). Nothing in a
repository needs re-running: 0.4.8 changes only how `/sdd:archive-pr` and
`/sdd:conformance-review` find the default branch (see [Skills](#skills)). Before, they trusted
the clone's `origin/HEAD`, which is set at clone time and never updated by a fetch, so after a
default-branch rename they worked on the old branch while start-work, which asks origin, used
the new one.

What changes for you:
- A `git remote set-head origin <branch>` you set by hand is no longer used while origin
  answers. Pass `--base` to `/sdd:conformance-review` to review against another branch.
- `/sdd:archive-pr` stops and asks you to confirm the branch whenever origin didn't answer.
- On Azure DevOps, `/sdd:archive-pr` still checks the branch against `az repos show`. Azure
  DevOps does answer `ls-remote --symref` (checked with git's protocol v2 against an Azure
  DevOps repository), but origin can be a mirror that lags it, and git and `az` sign in
  separately.
- `/sdd:conformance-review` asks origin over the network (no credential prompt), and diffs against
  `origin/<default>` after fetching it.

## Upgrading to 0.4.7

Update the plugin, then re-run `/sdd:init` in each repository. Two changes:

- **npm scripts on Windows.** `openspec`, `spec:validate` and `spec:check` ran `bash
  scripts/sdd/...`, which fails from `cmd.exe` (how npm runs scripts on Windows) without Git
  Bash on `PATH`, and runs WSL's bash where `C:\Windows\System32\bash.exe` comes first. They
  now run `node scripts/sdd/bash.mjs scripts/sdd/...`, which finds Git Bash on Windows and runs
  `bash` as before on macOS and Linux. `/sdd:init` updates each of the three still set to sdd's
  old value; one the repository changed is kept, with a warning. Set `SDD_BASH` to the full path
  of a bash.exe if Git for Windows is somewhere `bash.mjs` doesn't look (a bare `bash` would be
  looked up on `PATH`, and may be WSL's). This covers `npm run` only: CI and the agents run the
  scripts with `bash` directly, as before.
- **The Azure DevOps archive merge reads more strictly** (from a `/security-review` of the merge
  path). A reviewer vote other than 10, 5, 0, -5 or -10, or an `isRequired` other than true,
  false or null, ends `failed` instead of counting as an approval (a vote against still ends
  `refused`, naming the reviewer). Right before completing, `sdd-azure-pr.sh merge` reads the
  PR's branch on `origin` too, so a push Azure DevOps doesn't yet name as the PR's head ends
  `refused`. Where `origin` is a mirror that lags Azure DevOps, a push it hasn't copied yet
  isn't seen there, and only the completion's pin on the verified commit stands in the way.
  verify's success counts only when it also exits 0.

## Upgrading to 0.4.5

Update the plugin, then re-run `/sdd:init` in each repository to install 0.4.5's
`.claude/sdd-workflow.md`. It gains one rule: a UAT (an owner check) costs the owner as little
time and attention as possible: one link and at most one button that sets it up, only questions
the owner alone can answer, timings taken by the builder, and the kit checked by the builder
first. A repository that wrote its own version of this rule in `CLAUDE.md` can trim it to its
project specifics.

## Upgrading to 0.4.4

Update the plugin (`/plugin update sdd`; cloud sessions' setup does it for you). Nothing in a
repository needs re-running: 0.4.4 changes only the `/sdd:spec-review` skill. Its new pass I asks
three questions of a change (see the table above), and one left unanswered is a should-fix. A
fix that answers one with new behaviour can still call for another round under `/sdd:spec-fix`'s
rule.

## Upgrading to 0.4.3

Re-run `/sdd:init` to install 0.4.3's `sdd-archive.sh`. Its `verify` is stricter in two ways:
- It compares the archive PR's `openspec/` with the reproduction whatever the ignore rules say
  (`.gitignore`, `.git/info/exclude`, `core.excludesFile`). A rule like `[Pp]ackages/` or
  `[Bb]in/` could drop files from the reproduction, so an archive that left out a change's new
  main spec or archived delta could pass, while the complete one failed. `/sdd:archive-pr` now
  checks, before the archive and again before staging, that nothing else is under `openspec/`
  (`git status --porcelain --ignored -uall -- openspec`), then commits with
  `git add -A -f -- openspec`. It stops until `/sdd:init` has installed 0.4.3's script: the
  0.4.3 skill with an older verify would fail every archive that touches an ignored path. An
  archive PR committed without
  `-f` that is still open fails if it dropped an ignored file: commit the missing files with
  `-f` and verify again.
- A reproduction that fails part way, even without a message, ends
  `archive-mechanical: failure` with a reason, never `success`. One this checkout can't run
  (git can't stage the reproduction, the base-pin gate crashes, say) exits 3, so
  `sdd-azure-pr.sh merge` ends `failed`, not `refused`; its output then ends with a `- reason: `
  line in place of `- compared base`. A problem with the PR found before that still exits 1.
  The reproduction's checkout runs no git hooks.

## Upgrading to 0.4.2 on Azure DevOps

Re-run `/sdd:init` to install 0.4.2's `sdd-azure-pr.sh`, `sdd-azure.mjs` and `sdd-config.mjs`.
What changes in behavior:
- A "Minimum number of reviewers" policy a vote rejected now ends `refused`, not `review`: only
  one still waiting for approvals can be bypassed. Reviewers and votes, a build's expiry and a
  merge-strategy policy's settings are read strictly: one missing from what `az` prints ends
  `failed` rather than reading as no objection, a current build or any strategy. Merge-strategy
  policies are read from the PR's own policy evaluations too.
- verify failing to run in the checkout (OpenSpec not installed, say) ends `failed`, not
  `refused`. A build queued again right before completing ends `timeout`, to run again.
- `"specDiffComment": true` is accepted on Azure DevOps (the default, so it asks for nothing
  Azure DevOps can't do); `false` is still an error there.
- `sdd-azure-pr.sh` first checks for `node` and `az` (and warns without az's `azure-devops`
  extension). It rejects an option its mode doesn't take, or one given twice, and holds
  `--default` and `--source` to the same rule as a PR's source branch. Each `SDD_AZ_*` setting
  is at most 86400 seconds.
- `merge` fetches the PR's head into a ref of its own run (`refs/sdd/archive-pr-<id>-<pid>`).
  Once it has sent the completion, the ref is kept, and named, unless the run ends `completed`:
  completing deletes the source branch.
- `find` also reads the page past the first, which must be empty, in case Azure DevOps returns
  fewer open PRs than asked for.

## Upgrading to 0.4.1 on Azure DevOps

Re-run `/sdd:init` to install 0.4.1's `sdd-azure-pr.sh` and `sdd-azure.mjs`: the 0.4.1 skill
expects them. `sdd-azure-pr.sh merge` now refuses to verify unless `node_modules` was installed
from the default branch's lock file, so the checkout it runs in needs a committed
`package-lock.json` of lockfileVersion 2 or later (npm 7+), and `npm ci --ignore-scripts` (dev
dependencies included) run there with npm 7 or later. A repository on yarn or pnpm, or with an
older lock, can't complete archive PRs until it commits one.

## Upgrading to 0.4.0 on Azure DevOps

A repository on Azure DevOps set up by 0.3.x adopts it by re-running `/sdd:init`: it records
`sdd.host` and installs `sdd-azure.mjs` and `sdd-azure-pr.sh`, which `/sdd:archive-pr` needs.
Without `--no-ci` it also installs `.azure-pipelines/sdd-checks.yml`: create a pipeline from it,
add it to the default branch's Build Validation policy, and set `SDD_DEFAULT_BRANCH` on it if
the default branch isn't `main`. A repository that already runs `check-specs.sh` in its own
pipeline can keep that and pass `--no-ci`. Decide on `archiveBypassReviewers`: with a
minimum-reviewer policy and no bypass, every archive PR waits for one approval.

`sdd.host` is a 0.4.0 setting: sdd scripts from 0.3.x reject it as unknown, so every checkout of
the repository runs 0.4.0's scripts once it is recorded (they come with the commit that records
it).

## Upgrading from 0.1.0

Re-run `/sdd:init`. Then:
- **Pin the active changes.** `check-specs` now fails on an active change without
  `base-pins.json`; `/sdd:init` lists them. Check each one's deltas still hold the main spec's
  current text before pinning it. Or turn pins off with `"sdd": { "pins": false }`.
- **Private repositories:** 0.1.0's `sdd-checks` couldn't fetch the merge commit, and failed on
  every PR without running a check. 0.2.0 fixes it.
- **The session hook no longer runs install scripts.** If a project needs its dependencies'
  install scripts, a person runs `npm rebuild` once they trust the lock file.
- **Retiring a repository's own copies.** A repository with its own pin script, requirements
  check, main-spec diff or archive check can drop them once the new checks have run on a PR.
  Pins written by timzander.com's `spec:pin` are already in this format.


## Tests

```
node --test "plugins/sdd/scripts/unit/*.test.mjs"
bash plugins/sdd/scripts/test_sdd.sh
bash plugins/sdd/scripts/test_sdd.sh init optout
```

The unit tests (Node 22, for `--test` with a glob) run the scripts' pure rules in-process, in
seconds: the Azure DevOps remote, PR, policy, completion, archive-PR and install checks
(`sdd-azure.mjs`), the settings (`sdd-config.mjs`), which bash npm scripts run through
(`bash.mjs`), the GitHub reporter (`sdd-github.mjs`), the log-text cleaning (`sdd-specs.mjs`), and
the command lines and log text of `sdd-archive.mjs` and `check-specs.mjs`, and how
`sdd-azure-pr.mjs` reads its options, finds `az` and judges `verify`'s output.

The smoke test runs the installer and the installed scripts against real git repos and a stub
OpenSpec CLI, offline. It is split into areas (`scripts/areas/<area>.sh`, sharing `lib.sh`):
`test_sdd.sh` runs every area, or the ones named, prints each one's `ok:` lines and how long it
took, and `--list` names them. On Windows, Git Bash starts processes slowly, so run the area
you changed rather than all of them; the `symlinks` area prints `skip:` there unless `ln -s`
makes real links. CI (`test-sdd-scripts.yml`) runs the unit tests on Linux, macOS and Windows,
each area as its own job on Linux and macOS, and on Windows, also one job each, the areas where
Windows differs: `npm-scripts`, `check-specs` (a linked worktree's index path is `C:/...`
there), `pins`, `usage`, `init`, `azure-init`, `settings`, `session-report`, `texts`,
`installed`, `archive`, `verify`, `old-node`, and the `azure-pr-*` ones. `old-node`
also runs there on a real Node 20, which the scripts refuse.
