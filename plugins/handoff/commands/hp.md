---
description: Shortcut for /pickup. Resume interrupted work from this checkout's newest /handoff (or /hh) note, or find the notes in other worktrees and on remote branches.
argument-hint: "[optional: a note path in docs/handoffs/, or a full path to one in another worktree; defaults to this checkout's newest note]"
allowed-tools: Bash, Read, Write, Glob, ToolSearch, mcp__claude-code-remote__send_message
---

# hp: shortcut for /pickup

Read `${CLAUDE_PLUGIN_ROOT}/commands/pickup.md` and follow it exactly, with **$ARGUMENTS** as its
arguments. If that path still reads literally `${CLAUDE_PLUGIN_ROOT}` or doesn't exist, Glob for
`**/handoff/**/commands/pickup.md` under `~/.claude/plugins` (resolve `~` first), skip
candidates whose plugin folder has a `.orphaned_at` marker, and take the first that remains.
