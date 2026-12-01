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

After the merge, when a withdrawn-grants file is given, every entry it lists is
removed from permissions.allow (see drop_withdrawn), and each one removed is
reported on stderr. That is the only way the sync takes anything away.

Usage: merge_settings.py <base.json> <override.json> [<withdrawn.json>]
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


def drop_withdrawn(settings, withdrawn):
    """Remove every entry of `withdrawn` from settings["permissions"]["allow"].

    The match is exact and case-sensitive, like the merge's dedup, so a personal
    entry that differs by even one character is kept. Returns a new settings
    object (the input is not modified) and the removed entries, as (settings, removed),
    with removed in the order the entries appeared. Anything other than a list
    of strings at permissions.allow is left alone.
    """
    permissions = settings.get("permissions") if isinstance(settings, dict) else None
    allow = permissions.get("allow") if isinstance(permissions, dict) else None
    if not isinstance(allow, list):
        return settings, []
    drop = set(withdrawn)
    kept = [x for x in allow if not (isinstance(x, str) and x in drop)]
    removed = [x for x in allow if isinstance(x, str) and x in drop]
    if not removed:
        return settings, []
    # Copy rather than mutate: the merge can hand back the caller's own objects.
    return {**settings, "permissions": {**permissions, "allow": kept}}, removed


def load_withdrawn(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    allow = data.get("allow") if isinstance(data, dict) else None
    if not isinstance(allow, list) or not all(isinstance(x, str) for x in allow):
        raise ValueError(f"{path}: 'allow' must be a list of strings")
    return allow


def main():
    if len(sys.argv) not in (3, 4):
        print("usage: merge_settings.py <base.json> <override.json> [<withdrawn.json>]",
              file=sys.stderr)
        return 2
    try:
        with open(sys.argv[1], encoding="utf-8") as f:
            base = json.load(f)
        with open(sys.argv[2], encoding="utf-8") as f:
            override = json.load(f)
        withdrawn = load_withdrawn(sys.argv[3]) if len(sys.argv) == 4 else []
    except (OSError, ValueError) as exc:
        # json.JSONDecodeError is a ValueError
        print(f"error reading/parsing settings: {exc}", file=sys.stderr)
        return 1
    merged, removed = drop_withdrawn(merge(base, override), withdrawn)
    for rule in removed:
        print(f"removed withdrawn team grant: {rule}", file=sys.stderr)
    print(json.dumps(merged, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
