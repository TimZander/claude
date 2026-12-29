---
name: tfvc-search
description: Search and read Azure DevOps TFVC content (SQL schema scripts, etc.) via REST without a local workspace
allowed-tools: Bash
user-input: required
argument-hint: "[grep|read|ls] <args>  OR  <natural-language query>"
---

You help the user investigate Azure DevOps TFVC content without cloning or mapping a workspace. TFVC is typically used in this context to store SQL schema scripts (stored procs, functions, tables, views) that sit outside a git repo — so the common task is grepping across `.sql` files by name or content.

## Operations

The skill wraps `tfvc-search.py`, which exposes six subcommands:

- **`grep`** — recursive regex search under a scope path. Supports `--file-glob` to narrow by filename.
- **`read`** — fetch the full content of a single TFVC item.
- **`ls`** — list files/folders under a path (default one level; `--recursive` for full).
- **`changeset`** — show metadata for a single changeset: author, date, and comment, tab-separated on one line.
- **`changeset-files`** — list every file touched in a changeset as `changeType\tpath` lines.
- **`clear-cache`** — delete the file contents that `grep` has cached on this machine. Takes no arguments at all, not even `--org` or `--mirror`.

## Interpreting user intent

Translate natural-language asks into the right subcommand:

| User asks… | Run |
|---|---|
| *"find procs that reference ColumnX under `$/Foo/Bar`"* | `grep --scope '$/Foo/Bar' --pattern 'ColumnX' --file-glob '*.sql'` |
| *"show me the body of `$/Foo/Bar/dbo.MyProc.sql`"* | `read --path '$/Foo/Bar/dbo.MyProc.sql'` |
| *"what's under `$/Foo/Bar`"* | `ls --scope '$/Foo/Bar'` (or add `--recursive` if they ask for the full tree) |
| *"is there a function called `sales.GetCustomerOrders` under `$/Contoso Databases/RedGate/ContosoCustom`"* | `ls --scope '$/Contoso Databases/RedGate/ContosoCustom/Functions' --recursive` first, then `read --path '...'` on the hit |
| *"what's in changeset 1234?"* or *"who made changeset 1234?"* | `changeset --id 1234` |
| *"what files did changeset 1234 touch?"* | `changeset-files --id 1234` |
| *"clear the cache"* | `clear-cache` |

When the user names a SQL object by schema-qualified name (e.g. `sales.GetCustomerOrders`), the RedGate SQL Source Control layout is `$/<Project>/RedGate/<Db>/{Stored Procedures,Functions,Views,Tables,Synonyms,Security/Schemas}/<schema>.<Name>.sql`. Narrow the `--scope` by kind when you can (`Functions/` vs `Stored Procedures/`) — much faster than recursive grep over the whole DB.

## Invocation

**Prerequisite:** `az login` must be done (the script uses `az account get-access-token` for ADO auth). If the script errors with "run 'az login'", tell the user to authenticate and retry.

Run the script from this copy of the plugin:

```bash
MSYS_NO_PATHCONV=1 python '${CLAUDE_PLUGIN_ROOT}/scripts/tfvc-search.py' <subcommand> --org <ORG> --project "<PROJECT>" ...
```

The path is filled in when this command loads. Use it as it is, and don't search for the script: old versions of the plugin stay on disk, and a search can find one of those. If the path still reads literally `${CLAUDE_PLUGIN_ROOT}`, or Python can't open the file, tell the user to reinstall with `/plugin install tfvc-search@tzander-skills`, and stop.

**Always prefix with `MSYS_NO_PATHCONV=1` on Windows/Git Bash.** Without it, Git Bash rewrites the TFVC `$/...` path into `$<drive>:<mount>/...` before Python receives it — the script detects this mangling and errors out clearly, but prevention is cheaper than recovery. The env var is harmless on non-MSYS shells, so it's safe to always include.

Org and project must come from the user's repo/project `CLAUDE.md` (often stored under `## SQL Database Reference` or similar), or from the user directly. Do not guess.

For `changeset` and `changeset-files`, the invocation is simpler — no `--scope` or `--mirror` flags:

```bash
MSYS_NO_PATHCONV=1 python '${CLAUDE_PLUGIN_ROOT}/scripts/tfvc-search.py' changeset --org <ORG> --project "<PROJECT>" --id <ID>
MSYS_NO_PATHCONV=1 python '${CLAUDE_PLUGIN_ROOT}/scripts/tfvc-search.py' changeset-files --org <ORG> --project "<PROJECT>" --id <ID>
```

**ADO org-scope quirk:** The TFVC changeset REST endpoints (`/changesets/{id}` and `/changesets/{id}/changes`) are **org-scoped**, not project-scoped. Inserting the project in the URL path returns a 404. The script handles this automatically — pass `--project` for consistency but it is not used in the URL.

## Path-escaping footgun

TFVC paths start with `$` and often contain spaces — e.g. `$/Contoso Databases/RedGate/ContosoCustom`. In Bash:

- **Always single-quote the path:** `'$/Contoso Databases/RedGate/ContosoCustom'`. Double-quoting will make the shell try to expand `$/...` as a variable.
- **On Git Bash / MSYS, always prefix with `MSYS_NO_PATHCONV=1`** (as shown in the invocation block above). MSYS silently rewrites args that start with `/` into Windows-style paths *before* Python receives them — so `'$/Contoso Databases/...'` becomes `'$C:/Program Files/Git/Contoso Databases/...'` and the ADO API rejects it with `InvalidPathException`. The env var is harmless on non-MSYS shells.

## Local mirror (optional, much faster)

**Before making any REST call, check the conversation's loaded CLAUDE.md context for a documented TFVC mirror** — both the project-level `CLAUDE.md` and the user-global `~/.claude/CLAUDE.md`. Users commonly maintain a read-only local mirror of their TFVC subtree and want the skill to use it automatically without having to pass flags on every invocation.

Look for a section headed `## TFVC Mirror` (or similar) with two pieces of information:

- A **mirror path** — a local directory containing a checked-out copy of some TFVC subtree (e.g. `C:/temp/contoso-tfvc-readonly` or `/c/temp/contoso-tfvc-readonly`).
- A **mirror prefix** — the TFVC path that the mirror's root corresponds to (e.g. `$/Contoso Databases/RedGate/ContosoCustom`).

If both are present in CLAUDE.md, **always pass `--mirror` and `--mirror-prefix` on every `grep`, `read` and `ls`** — no need to ask the user or mention it. Project-level CLAUDE.md wins over the user-global one if they disagree. If only one of the two values is documented, treat the mirror as absent and fall back to REST.

Full invocation with mirror:

```bash
MSYS_NO_PATHCONV=1 python '${CLAUDE_PLUGIN_ROOT}/scripts/tfvc-search.py' grep \
  --org <ORG> --project "<PROJECT>" \
  --scope '<TFVC_PATH>' \
  --pattern 'ColumnX' --file-glob '*.sql' \
  --mirror '<MIRROR_PATH>' \
  --mirror-prefix '<MIRROR_PREFIX>'
```

When the mirror covers the full scope, the script skips REST entirely and walks the local filesystem — orders of magnitude faster and works offline. `read` also prefers the mirror on a per-file basis. The two flags must be given together or the script errors out.

**If no mirror is documented and a REST call is needed:** emit this tip to the user *before* the call:

> Running this search via REST. If you have (or can create) a read-only local mirror of the TFVC subtree, add a block like this to your `~/.claude/CLAUDE.md` once and I'll use it automatically on every future call — much faster, works offline:
>
> ```markdown
> ## TFVC Mirror
>
> - Mirror path: <local directory, e.g. /c/temp/contoso-tfvc-readonly>
> - Mirror prefix: <TFVC path that directory mirrors, e.g. $/Contoso Databases/RedGate/ContosoCustom>
> ```

Then proceed with the REST call. If the user acknowledges they don't have a mirror / don't want one, drop the tip entirely.

## Output format

- `grep` prints `path:line:text` (grep-compatible) — one match per line.
- `read` writes raw file content to stdout.
- `ls` prints one path per line; folders get a trailing `/`.
- `changeset` prints one tab-separated line: `id\tauthor\tdate\tcomment`.
- `changeset-files` prints one tab-separated line per changed item: `changeType\tpath`.

Results go to stdout. `grep` also reports on stderr: the number of files it will search, a progress line every 10 seconds, retries and pauses, and a `Done:` total. Its exit code is 0 when it searched everything, 3 when some files could not be read, and 1 or 2 when it could not run or was stopped by an error. After 1 or 2, any matches already printed are only part of the results: tell the user that the search did not finish, and why.

## Cache

`grep` keeps the files it downloads in a cache on this machine, and downloads a file again only when its changeset has changed. Results are always current, because every search still asks the server for the current file list. The `Searching N files (D to download, ...)` line shows how much is left to download, and only those files count toward `--max-files`. Don't pass `--no-cache` unless the user asks for it. Run `clear-cache` only when the user asks, or when a warning tells you to. If a warning says that the cache is off for another reason, pass that reason on to the user.

## Large searches

Over REST, `grep` downloads every file in scope that isn't in the cache. With the default `--workers` that was about 70 files a second when measured, so a 20,000-file database took about 5 minutes; it is slower when Azure DevOps throttles. A long silence looks like a hang to the user, so:

- **Narrow first.** Use `--scope` for the kind of object (`Tables`, `Functions`, `Views`) and `--file-glob` for names. Search a whole database only when the question needs it. When you don't know how big a scope is, count its files first with `ls --recursive ... | grep -vc '/$'`, which takes seconds. If `ls` prints an error, ignore the count.
- **Before a search of more than about 2,000 files**, say in a short message which scope you are searching, how many files it has and roughly how long it will take: minutes if this scope hasn't been searched on this machine before, seconds if it has.
- **Run every command in the foreground with a Bash `timeout` of 600000**, one search at a time. Retries can make even `read` and `ls` outlast the default timeout. Don't start it in the background and wait in a `sleep` loop.
- **Leave stderr visible.** Don't redirect it to a file or `/dev/null`, and don't pipe `2>&1` into `head`. When a pattern may match hundreds of lines, redirect stdout to a temporary file, then count the matches and show the user a sample, so that the result doesn't fill the conversation.
- **If it stops because the search is over `--max-files`**, split it by subfolder and run the parts one after another. After that, the whole scope can be searched in one run, because its files are cached. If one folder is over the limit by itself, split it with several `--file-glob` values that together cover every name, for example `'dbo.[a-m]*'`, `'dbo.[!a-m]*'` and one for each other schema. Don't raise the limit: the default is about what fits in the 10-minute timeout when Azure DevOps isn't throttling.
- **If the timeout ends a search**, its results are incomplete, but the files it downloaded are in the cache. Run the same command again to continue from there.
- **If it exits with 3**, tell the user that the results are incomplete, and how many files could not be read.
- In your answer, say which scope you searched and how many files that was.

## Out of scope

This skill is read-only: no check-ins, edits, or branching. Changeset history search (e.g. "all changesets by author X since date Y") is also out of scope — use `changeset` and `changeset-files` to inspect a specific known changeset ID. If the user wants the current *deployed* state of a SQL object (rather than source-controlled), that requires a separate live-DB path — not provided here — and may be against policy in some projects. Do not reach for `sqlcmd` without explicit user consent.
