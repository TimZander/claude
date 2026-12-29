# craft-stage

Writes a `git add` command for the files worth staging, and leaves out build output, IDE files and other junk. It never runs the command; you paste it.

## Usage

```
/craft-stage
```

## What it does

1. Reads `git status` and the staged and unstaged diff stats.
2. Leaves out junk: build output (`bin/`, `obj/`, `out/`, `dist/`, `build/`), IDE files, OS files, logs, temp and cache files, package folders (`node_modules/`, `packages/`), and untracked files that match `.gitignore`.
3. Lists what it left out, grouped by reason.
4. Copies one `git add file1 file2 ...` command to the clipboard and prints it.

Check the left-out list when your source lives in a folder with one of those names, such as `packages/` in a monorepo.

## Requirements

- `git`
- A clipboard tool: `pbcopy` on macOS, `xclip` or `xsel` on Linux, `clip` on Windows. The command is also printed, so you can copy it by hand.

## Related

`/craft-stage-commit-push` also writes the commit message and pushes.
