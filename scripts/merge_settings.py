#!/usr/bin/env python3
"""Deep-merge team settings (base) into user settings (override) for setup-env.sh.

Replaces the jq-based merge so the sync works without jq (which is often absent
on Windows/Git-Bash, where it silently skipped the whole settings sync). Prints
the merged JSON to stdout.

Semantics match scripts/Merge-JsonObjects.ps1 (the PowerShell path):
  - objects deep-merge key-by-key; the override (user) wins on scalar conflict
  - arrays union with order-preserving, case-sensitive dedup (base items first,
    then override items not already present)
  - a null on either side heals toward the non-null side (a corrupted
    "permissions": null keeps the team value instead of crashing/erasing)
  - object keys containing whitespace (a prior-corruption signature) are dropped
    so a corrupted file self-heals on the next sync

After the merge, every entry the withdrawn list names under "allow" is removed
from permissions.allow, and every one under "ask" from permissions.ask (see
drop_withdrawn). Each removal is reported on stderr.
That is the only way the sync takes anything away. If the list cannot be read,
the merge still happens, so new team ask rules are still delivered: a warning
goes to stderr, nothing is removed, and the exit code is 3.

Usage: merge_settings.py <base.json> <override.json> <withdrawn.json>

Exit codes: 0 merged JSON on stdout; 3 merged JSON on stdout but the withdrawn
list was unreadable, so no entry was removed; 1 base or override unreadable,
nothing on stdout; 2 usage error.
"""
import json
import sys


def merge(base, override):
    if override is None:
        return base
    if base is None:
        return override
    if isinstance(base, dict) and isinstance(override, dict):
        result = {}
        # base keys first (in order), then override-only keys
        keys = list(base.keys()) + [k for k in override if k not in base]
        for k in keys:
            if any(c.isspace() for c in k):
                print(f"skipping corrupted settings key (contains whitespace): {k!r}",
                      file=sys.stderr)
                continue
            if k in base and k in override:
                result[k] = merge(base[k], override[k])
            elif k in override:
                result[k] = override[k]
            else:
                result[k] = base[k]
        return result
    if isinstance(base, list) and isinstance(override, list):
        seen, out = set(), []
        for item in base + override:
            key = item if isinstance(item, str) else json.dumps(item, sort_keys=True)
            if key not in seen:
                seen.add(key)
                out.append(item)
        return out
    return override


KEEP_HINT = ("To keep a grant as your own rule, re-add it as an exact command, e.g. Bash(git log --oneline -20). "
             "A trailing * would also allow flags that write files, such as --output, "
             "and an allow rule skips the auto-mode classifier.")


def drop_withdrawn(settings, withdrawn, key="allow"):
    """Remove every entry of `withdrawn` from settings["permissions"][key].

    The match is exact and case-sensitive, like the merge's dedup, so a personal
    entry that differs by even one character is kept; every copy of a withdrawn
    entry goes. Non-string items in the list are kept where they are. Returns a new
    settings object (the input is not modified) and the removed entries in the
    order they appeared, as (settings, removed). If permissions[key] is not a
    list, nothing is removed.
    """
    permissions = settings.get("permissions") if isinstance(settings, dict) else None
    rules = permissions.get(key) if isinstance(permissions, dict) else None
    if not isinstance(rules, list):
        return settings, []
    drop = set(withdrawn)
    kept = [x for x in rules if not (isinstance(x, str) and x in drop)]
    removed = [x for x in rules if isinstance(x, str) and x in drop]
    if not removed:
        return settings, []
    # Copy rather than mutate: the merge can hand back the caller's own objects.
    return {**settings, "permissions": {**permissions, key: kept}}, removed


def load_withdrawn(path, key="allow"):
    """Read one list, "allow" or "ask", from the withdrawn list file: a JSON
    object whose "allow" is a list of strings (an empty list is valid), and
    whose "ask", when present, is one too. An absent "ask" reads as []. Both are
    checked whichever is asked for, so a half-valid file removes nothing. A
    UTF-8 BOM is accepted. Raises OSError if the file cannot be read and
    ValueError if it is not that shape.
    scripts/Remove-WithdrawnGrants.ps1 (Read-WithdrawnGrants) accepts exactly the
    same files; scripts/fixtures/withdrawn-lists.json holds the shared cases.
    """
    with open(path, encoding="utf-8-sig") as f:
        data = json.load(f)
    lists = {"allow": data.get("allow"), "ask": data.get("ask", [])} if isinstance(data, dict) else {}
    if not lists or not all(isinstance(rules, list) and all(isinstance(x, str) for x in rules)
                            for rules in lists.values()):
        raise ValueError(f"{path}: expected a JSON object whose 'allow' (and 'ask', if present) "
                         "is a list of strings")
    return lists[key]


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 3:
        print("usage: merge_settings.py <base.json> <override.json> <withdrawn.json>",
              file=sys.stderr)
        return 2
    base_path, override_path, withdrawn_path = argv
    try:
        with open(base_path, encoding="utf-8") as f:
            base = json.load(f)
        with open(override_path, encoding="utf-8") as f:
            override = json.load(f)
    except (OSError, ValueError) as exc:
        # json.JSONDecodeError and UnicodeDecodeError are ValueErrors.
        print(f"error reading/parsing settings: {exc}", file=sys.stderr)
        return 1
    merged = merge(base, override)
    try:
        withdrawn = load_withdrawn(withdrawn_path)
        withdrawn_ask = load_withdrawn(withdrawn_path, "ask")
    except (OSError, ValueError) as exc:
        print(f"warning: could not read the withdrawn-grants list ({exc}). The team "
              "settings were merged, but no withdrawn entry was removed.", file=sys.stderr)
        print(json.dumps(merged, indent=2))
        return 3
    merged, removed = drop_withdrawn(merged, withdrawn)
    merged, removed_ask = drop_withdrawn(merged, withdrawn_ask, "ask")
    for rule in removed:
        print(f"removed withdrawn team grant: {rule}", file=sys.stderr)
    for rule in removed_ask:
        print(f"removed withdrawn team ask rule: {rule}", file=sys.stderr)
    if removed:
        print(KEEP_HINT, file=sys.stderr)
    print(json.dumps(merged, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
