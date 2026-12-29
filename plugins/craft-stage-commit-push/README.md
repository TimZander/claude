# craft-stage-commit-push

Writes one command that stages the files worth committing, commits them with a message, and pushes. It never runs the command; you paste it.

## Usage

```
/craft-stage-commit-push
/craft-stage-commit-push the retry backoff fix
```

Describe a piece of work to stage only the files that belong to it. Use this when one working tree holds two unrelated changes.

## What it does

1. Stops if you are on `main` or `master`.
2. Leaves out junk files, by the same rules as `/craft-stage`, and lists them.
3. If you described a piece of work, leaves out files that don't clearly belong to it, and lists those separately.
4. Writes the message, in the same style as `/craft-commit`.
5. Copies `git add ... && git commit -m "..." && git push` to the clipboard and prints it. It never force pushes.

Two things to know:

- **Files you already staged go into the commit**, even when they don't match the work you described. Unstage them first if they don't belong.
- **Each step runs only if the one before it succeeds.** If a hook rejects the commit, nothing is pushed.

On Windows, the command uses PowerShell syntax: `git add ...; if ($?) { git commit -m "..."; if ($?) { git push } }`. Paste it into PowerShell, not Git Bash.

## Requirements

- `git`, and a branch that already has an upstream. For a new branch, run `git push -u origin <branch>` once, or set `push.autoSetupRemote`.
- A clipboard tool: `pbcopy` on macOS, `xclip` or `xsel` on Linux, `clip` on Windows. The command is also printed, so you can copy it by hand.

## Related

`/craft-stage`, `/craft-commit` and `/craft-commit-push` do the same work in smaller steps.
