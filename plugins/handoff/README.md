# handoff

Deliberate continuity between contexts. `/handoff` writes a short resume note for the work in
progress; `/pickup` reads it back and continues from where it stopped. The flow is
**`/handoff` → `/clear` → `/pickup`**: aim a note, wipe the context on purpose, rehydrate from
the note, instead of relying on the harness's automatic compaction, which keeps the facts and
loses the intent.

It works the same in a terminal, the desktop app and a cloud session. In a cloud session, use
`/handoff:relay` instead of `/clear` (see below).

## Install

```
/plugin install handoff@tzander-skills
```

## Commands

| Command | What it does |
|---|---|
| `/handoff [note]` | Writes `docs/handoffs/<date>.md` with four sections (Current state, Next action, Remaining work, Decisions & gotchas), lists anything left stranded (uncommitted or unpushed work, debug probes, background processes, worktrees), and deletes an older note it replaces |
| `/pickup [note]` | Takes the newest note in this checkout, checks it against `git status` before trusting it, carries the decisions forward, deletes the note, and starts on the next action |
| `/handoff:relay [note]` | Cloud sessions only: writes and pushes a note, starts a new cloud session on the same branch that runs `/pickup` on it, and archives this one once the new session reports its pickup |
| `/hh [note]`, `/hp [note]`, `/hr [note]` | Shortcuts for `/handoff`, `/pickup` and `/handoff:relay` |

### Several worktrees

A note belongs to the checkout that holds its work: `/handoff` writes it there, and `/pickup`
resumes the notes of the checkout it runs in, so run `/pickup` from the same folder. `/pickup`
also looks in the repository's other worktrees on this machine (`handoff.sh elsewhere`). It tells
you where those notes are, with their branches and next actions, but doesn't resume one from
the wrong folder unless you tell it to, because the branch and the uncommitted files are over
there. To do that, give it the note's full path.

A committed note has a copy on every branch cut from its branch, so it can be listed for several
worktrees. In a repository with a separate git directory (`git init --separate-git-dir`), git
doesn't record where the main checkout is; `elsewhere` then says that it can't look there.

### Cloud sessions: relay instead of `/clear`

In a cloud session, `/clear` starts a new transcript but keeps the old one, and a worker restart
after an idle spell can bring back the conversation from before the first `/clear`
([#247](https://github.com/TimZander/claude/issues/247)). That context doesn't remember its own
later work: it finds commits it doesn't recognize and decides another session made them.

`/handoff:relay` avoids the second transcript. It:

1. refuses while background shells, subagents or workflows are still running, since archiving
   the session kills them;
2. writes the note, with a fifth section, **Recreate the environment**: the commands a fresh
   clone needs (worktrees, dependencies, deeper history). `/pickup` runs without asking the ones
   the repository's default branch allows in `.claude/settings.json` (`handoff.sh allowed`), and
   shows the rest and asks before running them, once it has checked the branch; only then does it
   check the rest of the note against the repository and delete it;
3. commits and pushes it, then runs `handoff.sh relay`, which fetches the branch and refuses
   unless everything is on `origin/<branch>` (tracked under the same name, no uncommitted
   changes, nothing unpushed or unpulled, not on `main`), and lists what the clone won't have:
   untracked and ignored files, stashes, local branches with commits on no remote, and other
   worktrees with their uncommitted and unpushed counts;
4. starts a new cloud session on the same branch (`source_revision` and `outcome_branch`), with
   `/handoff:pickup <note>` as its only prompt;
5. gives you its link, and archives this session once the new one has picked up: `/pickup`
   messages the old session when it's done, so you don't have to confirm (you still can).

`/handoff` still works in a cloud session, for a pause or when relay isn't available, but it
never suggests `/clear` there: it warns against it and points to relay, a later `/pickup` in a
new session, or carrying on in this one.

The new session may ask for tool approvals again: it inherits this session's permission mode,
never a wider one.

### When to relay: past 300k tokens

Every request re-reads the whole context, so each round of a long session costs more than the
last. A session that orchestrates others (dispatching lanes, merging their PRs) reads its
`context_usage` from `get_session` at each natural break (a PR merged, a lane reported, a wait
on CI) and relays once `used_tokens` passes **300,000**, at that break, never mid-edit or
mid-verification. Lanes are exempt for now.

The number came from TimZander/AudioClassifier, where five measured relays kept it (its ADR 0703,
superseding 0243): 300k is within 4–11% of the cheapest point, while relaying late cost 55–76%
more, so keeping to it matters more than its exact value. A relay chain is at most 8 sessions deep
(`lineage.limit` in `get_session`). The rule reaches cloud sessions through the
`~/.claude/CLAUDE.md` that `plugins/sdd/cloud-setup.sh` writes, because a command's text is
read only when the command runs.

### Notes stay off the base branch

A note is disposable task state, so it should never merge into `main` with the work:

- **Local by default.** `/handoff` adds `docs/handoffs/` to the repository's
  `.git/info/exclude`, a local ignore list that is never committed. Notes don't show in
  `git status` and no `git add -A` picks them up. There is no index: a note waits to be picked
  up for as long as its file exists.
- **Deleted on pickup.** Once `/pickup` has checked a note against the repository, and moved
  anything lasting from its "Decisions & gotchas" into `CLAUDE.md` or an ADR, it deletes it.
- **Committed only to outlive a container.** A note you `/clear` past and `/pickup` straight away
  needs nothing more: the file is still there. A cloud session's container is reclaimed after a
  period of inactivity, so there `/handoff` commits and pushes the note without asking. That commit
  holds only the note, goes on the current branch (never `main` or `master`), and is never
  forced. A later session finds it with `/pickup`, which looks on remote branches when this
  checkout has none, and whose deletion is a commit of its own, pushed, so the branch stops
  adding the note. On `main` (a PR that merged before pickup) the deletion is staged for the
  next work branch's first commit, since the script never commits there.
- **Guarded at PR time.** `/craft-pr` stops if the branch still adds a note under
  `docs/handoffs/`, so one that was never picked up can't slip into a PR.

Outside a cloud session nothing is committed unless you ask. An older version kept an index at
`docs/handoffs/README.md`; it is no longer read, and can be deleted.

## Files

- `commands/handoff.md`, `commands/pickup.md`, `commands/relay.md`: the commands;
  `commands/hh.md`, `commands/hp.md` and `commands/hr.md` are shortcuts that follow them.
- `scripts/handoff.sh`: the bookkeeping they call: `state`, `new`, `open`, `elsewhere`,
  `remote`, `commit`, `relay`, `allowed`, `drop` (see its header).

## Tests

```
bash plugins/handoff/scripts/test_handoff.sh
```

Runs against real git repos with a bare origin, offline. CI runs it on Linux and macOS
(`test-handoff-scripts.yml`).

## Attribution

Adapted from the `/handoff` and `/pickup` commands of
[keystone](https://github.com/j-loyd/keystone) by Jordan Loyd (version 0.9.0), under the MIT
License. Changes here: the bookkeeping moved into a tested script, and the index was dropped in
favor of deleting a note once it is picked up; keystone's
`subagent-driven-development` run-state resume, `/pause` and `/learn` hand-offs were left out;
cloud sessions can commit and push a note so it outlives the container; and `/handoff:relay`
continues the work in a new cloud session instead of a `/clear`.

keystone's license notice:

```
MIT License

Copyright (c) 2026 Jordan Loyd

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
