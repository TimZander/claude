# craft-commit

Writes a commit message for the staged changes, as text and as a `git commit` command. It never runs the command; you paste it.

## Usage

```
/craft-commit
```

Stage your changes first, by hand or with `/craft-stage`.

## What it does

1. Reads the staged diff only. Unstaged changes don't affect the message.
2. Writes the message: a capitalized, imperative subject with no final period, 50 characters or fewer (72 at most). It adds a body only when the reason for the change isn't obvious, and the body says why, not what.
3. Prints the message, then copies a `git commit -m` command to the clipboard and prints that too.

On Windows, a command with a body uses PowerShell syntax. Paste it into PowerShell, not Git Bash.

## Requirements

- `git`
- A clipboard tool: `pbcopy` on macOS, `xclip` or `xsel` on Linux, `clip` on Windows. The command is also printed, so you can copy it by hand.

## Related

`/craft-commit-push` adds the push.
