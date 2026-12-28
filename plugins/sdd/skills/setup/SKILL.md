---
name: setup
description: Install the pinned OpenSpec CLI and generate its /opsx commands in this checkout, by itself when the files that decide what gets installed are the default branch's, else leaving it to a person. Use when an sdd line or an error says OpenSpec isn't installed, or /opsx commands are missing, such as in a new git worktree, and the work needs them.
---

# Set up this checkout

`node_modules` and the `/opsx:*` commands are gitignored, so every new worktree or clone starts
without them. Setting up runs code the checkout chooses, so the plugin's script first checks
that all of it is the default branch's, which was reviewed when it merged.

1. Run, from the checkout, with a timeout of 10 minutes (`npm ci` can take some):

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/sdd-setup.sh"
   ```

   If that path still reads literally `${CLAUDE_PLUGIN_ROOT}` or the file doesn't exist, Glob for
   `cache/tzander-skills/sdd/*/scripts/sdd-setup.sh` under `~/.claude/plugins` (resolve `~` to an
   absolute path first), skip any candidate whose plugin folder contains a `.orphaned_at` marker,
   and take the one whose `.claude-plugin/plugin.json` has the highest `version`.

2. Act on its last line:
   - `sdd-setup: ready`: go on with the work. `/opsx:*` commands generated now appear in a new
     session; until then, read the skill's own file in `.claude/skills/openspec-*/`.
   - `sdd-setup: left-to-person`: nothing ran. Tell the user what the `- ` lines name. If the
     branch is only behind the default branch, merging the default branch in may settle it; offer
     that. A line about Windows line endings names its own fix, which goes to the default branch. Otherwise the user reads those files, and then runs `bash scripts/sdd/setup.sh` or asks
     you to.
   - `sdd-setup: incomplete`: setup ran; report its `sdd: warning:` lines.
   - `sdd-setup: failed`: report the `- ` line.

Never get past `left-to-person` by yourself: don't run the install another way, use another
checkout's `node_modules`, or restore or edit the files it names to make them match.
