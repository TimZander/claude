# craft-commit-push

Writes a commit message for the staged changes, and one command that commits and pushes. It never runs the command; you paste it.

## Usage

```
/craft-commit-push
```

Stage your changes first, by hand or with `/craft-stage`.

## What it does

1. Stops if you are on `main` or `master`.
2. Reads the staged diff and writes the message, in the same style as `/craft-commit`.
3. Copies `git commit -m "..."; git push` to the clipboard and prints it. It never force pushes.

The two commands are joined with `;`, so the push runs even if the commit fails, for example when a hook rejects it. That pushes any earlier commits you hadn't pushed yet.

On Windows, a command with a body uses PowerShell syntax. Paste it into PowerShell, not Git Bash.

## Requirements

- `git`, and a branch that already has an upstream. For a new branch, run `git push -u origin <branch>` once, or set `push.autoSetupRemote`.
- A clipboard tool: `pbcopy` on macOS, `xclip` or `xsel` on Linux, `clip` on Windows. The command is also printed, so you can copy it by hand.

## Related

`/craft-commit` leaves out the push. `/craft-stage-commit-push` also stages.
