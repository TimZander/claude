# tfvc-search

Search and read Azure DevOps TFVC content (typically SQL schema scripts — stored procs, functions, views, tables) via the TFVC REST API. No workspace mapping, no cloning, no `tf.exe`.

## Install

```
/plugin install tfvc-search@tzander-skills
```

## Prerequisites

- **Azure CLI (`az`)** on `PATH` — the script picks up your existing credentials via `az account get-access-token`.
- **`az login`** completed at least once. If not, the skill will tell you.
- **Python 3.9 or later** on `PATH` — stdlib only, no external dependencies.

## Usage

Invoke via `/tfvc-search` with a natural-language query, or run the script directly:

```bash
python path/to/tfvc-search.py grep \
  --org <ORG> --project "<PROJECT>" \
  --scope '$/Path/To/Scope' \
  --pattern 'RegexHere' \
  [--file-glob '*.sql'] \
  [--workers 16] [--max-files 30000] [--no-cache] \
  [--mirror /local/path --mirror-prefix '$/Matching/Tfvc/Path']

python path/to/tfvc-search.py read \
  --org <ORG> --project "<PROJECT>" \
  --path '$/Path/To/File.sql'

python path/to/tfvc-search.py ls \
  --org <ORG> --project "<PROJECT>" \
  --scope '$/Path/To/Scope' [--recursive]

python path/to/tfvc-search.py changeset \
  --org <ORG> --project "<PROJECT>" \
  --id <CHANGESET_ID>

python path/to/tfvc-search.py changeset-files \
  --org <ORG> --project "<PROJECT>" \
  --id <CHANGESET_ID>

python path/to/tfvc-search.py clear-cache
```

> **ADO org-scope note:** The `changeset` and `changeset-files` endpoints are org-scoped (`/dev.azure.com/{org}/_apis/tfvc/changesets/...`). `--project` is accepted for consistency but is not used in the URL.

## Optional: local mirror

If your team keeps a read-only local mirror of the TFVC subtree (e.g. `C:/temp/contoso-tfvc-readonly/`), the skill can use it automatically instead of REST — orders of magnitude faster, works offline, and avoids any org policy against reaching live TFVC during investigation.

**Setup (one-time):** add a `## TFVC Mirror` block to your `~/.claude/CLAUDE.md` with your mirror path and the TFVC scope it mirrors. The skill's command markdown instructs Claude to pick these up on every invocation — no flags needed after that.

```markdown
## TFVC Mirror

- Mirror path: /c/temp/contoso-tfvc-readonly
- Mirror prefix: $/Contoso Databases/RedGate/ContosoCustom
```

Once that's in place, `/tfvc-search find procs referencing ColumnX` will walk the local mirror instead of hitting ADO. No per-call flags, no re-explaining the mirror each session.

If you only have a mirror for some subtrees, document just those — the skill falls back to REST when the requested scope isn't under the mirror prefix.

**Manual override:** you can still pass `--mirror` and `--mirror-prefix` explicitly on the command line if you want to point at a different mirror for a one-off call. The two flags must be given together.

## Output

- `grep` → `path:line:text` (grep-compatible)
- `read` → raw file content to stdout
- `ls` → one path per line; folders get a trailing `/`

Output is UTF-8. `grep` also reports on stderr: the number of files it will search, progress every 10 seconds, retries and pauses, and a total.

| `grep` exit code | Meaning |
|---|---|
| 0 | Every file was searched (whether or not anything matched) |
| 3 | Some files could not be read, so the results are incomplete |
| 1 or 2 | The search could not run, or was stopped by an error. Matches already printed are incomplete |
| 130 | Stopped with Ctrl-C |

Over REST, `grep` downloads every file in scope that isn't in the [cache](#cache), 16 at a time (`--workers`, 1 to 32). When measured, a 20,000-file database took about 5 minutes. A search that would download more than 30,000 files stops before it starts (`--max-files`). Throttled requests, timeouts and dropped connections are retried, and all workers pause when Azure DevOps asks for it. The search stops when 10 files in a row fail because of the server or the network.

## Cache

`grep` keeps the files it downloads and reuses each one until its changeset changes. Results stay current, because every search still gets the current file list from the server. When measured on a 20,000-file database, the first search took about 5 minutes, a repeat took 14 seconds, and the cache took 45 MB.

- **Where:** `~/.cache/tfvc-search/content.sqlite3`, or `$XDG_CACHE_HOME/tfvc-search/`. Set `TFVC_SEARCH_CACHE_DIR` to an absolute path to use another folder. It must be on a local disk: SQLite's shared mode doesn't work on network drives.
- **What it holds:** a plain-text copy of every file `grep` downloaded, including files you may lose access to later. When a search finds that a file is gone from the server, its copy is removed. Nothing else is, so the cache grows with the scopes you search. Run `clear-cache` to delete it, or use `--no-cache` to search without it.
- **What uses it:** only `grep`. `read` never does.
- **When it fails:** a search that can't read the cache prints a warning and downloads the files instead, up to `--max-files`. If it can't write to the cache, it still uses what is there.
- **Clearing it:** wait for running searches to finish first. On Windows `clear-cache` refuses while one is running; elsewhere, that search's downloads are not kept.

## Path-escaping note

TFVC paths start with `$` and often contain spaces. Two rules on Bash:

1. **Always single-quote the path:** `'$/Contoso Databases/RedGate/ContosoCustom'`. Double quotes will make the shell try to expand `$/…` as a variable.
2. **On Git Bash / MSYS, always prefix the command with `MSYS_NO_PATHCONV=1`.** Without it, MSYS rewrites `'$/Foo/Bar'` into `'$C:/Program Files/Git/Foo/Bar'` before Python receives the arg, and ADO rejects the call. The variable is harmless on non-MSYS shells, so you can always include it. **Caveat:** if you invoke via an absolute POSIX path (e.g., `/c/Users/.../tfvc-search.py`), `MSYS_NO_PATHCONV=1` also blocks translation of that path — run `cygpath -m "$SCRIPT"` first to convert it to a Windows path before disabling translation.

```bash
MSYS_NO_PATHCONV=1 python tfvc-search.py ls \
  --org contoso --project "Contoso Databases" \
  --scope '$/Contoso Databases/RedGate/ContosoCustom'
```

## Scope (v1)

Read-only: `grep`, `read`, `ls`. No check-ins, edits, branching, or changeset history. Live-DB inspection (current deployed state via `sqlcmd`) is explicitly out of scope — it's a separate concern with its own policy considerations.

## Tests

```bash
python plugins/tfvc-search/scripts/test_tfvc-search.py
```

Tests mock both `az` and `urllib.request.urlopen` — no network required.
