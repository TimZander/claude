# setup-newrelic

Finds the New Relic applications that belong to a repository and records them in its `CLAUDE.md`, so later sessions don't have to look them up.

## Usage

```
/setup-newrelic
```

Run it once per repository, and again when an application is added or renamed.

## What it does

1. Reads your New Relic account IDs from the `## New Relic` section of `~/.claude/CLAUDE.md`. It stops if there are none.
2. Works out likely application names from the repository name, the folder name and project files such as `package.json` and `*.csproj`.
3. Searches every account for those names, with and without environment suffixes such as `-Dev`, `-Staging` and `-Prod`. If nothing matches, it lists the names it tried and asks for the right one.
4. Adds a `## New Relic` section to the repository's `CLAUDE.md`, or updates the one there, with each application's name and entity GUID by environment.
5. Lists the environments it expected but couldn't find.

It edits `CLAUDE.md` directly and doesn't commit. The section holds your application names and entity GUIDs, so think before you commit it to a public repository.

## Requirements

- The New Relic MCP server, set up in Claude Code under the name `newrelic`
- Your account IDs in `~/.claude/CLAUDE.md`:

  ```markdown
  ## New Relic
    - Account 1234567
  ```
