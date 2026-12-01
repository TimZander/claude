#!/usr/bin/env python3
"""Unit tests for merge_settings.merge (issue #203). Run:
    python3 scripts/test_merge_settings.py
Exit 0 on pass, 1 on failure.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from merge_settings import drop_withdrawn, load_withdrawn, merge

fails = []


def chk(cond, desc):
    print(("  ok: " if cond else "  FAIL: ") + desc)
    if not cond:
        fails.append(desc)


# deep merge + override wins
chk(merge({"k": "base"}, {"k": "over"})["k"] == "over", "override wins on scalar conflict")
chk(merge({"a": {"x": 1}}, {"a": {"y": 2}}) == {"a": {"x": 1, "y": 2}}, "objects deep-merge")

# array union: order-preserving, case-sensitive dedup
chk(merge({"a": ["z", "m"]}, {"a": ["m", "new"]})["a"] == ["z", "m", "new"],
    "array union is order-preserving + deduped")
chk(len(merge({"a": ["Bash(git log:*)"]}, {"a": ["bash(GIT LOG:*)"]})["a"]) == 2,
    "array union is case-sensitive")

# null heal (matches the PowerShell path: never crash/erase on a null)
chk(merge({"permissions": {"allow": ["x"]}}, {"permissions": None}) == {"permissions": {"allow": ["x"]}},
    "null override heals to base")
chk(merge({"k": None}, {"k": "v"})["k"] == "v", "null base yields override")

# whitespace-key drop (self-heal of a prior-corruption signature)
healed = merge({"permissions": {"allow": []}}, {"a b c": None, "tui": "x"})
chk("a b c" not in healed, "whitespace garbage key dropped")
chk(healed.get("tui") == "x", "clean keys survive the guard")

# the #201 real-world shape: single-key base + corrupted override
real = merge(
    {"permissions": {"allow": ["Bash(gh pr view:*)"], "deny": []}},
    {"permissions garbage": None,
     "permissions": {"allow": ["Bash(dotnet test *)"]},
     "tui": "dark"},
)
chk("permissions garbage" not in real, "corrupted key dropped (real-world shape)")
chk("Bash(gh pr view:*)" in real["permissions"]["allow"]
    and "Bash(dotnet test *)" in real["permissions"]["allow"], "allow unioned (real-world shape)")
chk(real["tui"] == "dark", "user pref preserved (real-world shape)")

# idempotency: re-merging an already-merged result changes nothing
base = {"permissions": {"allow": ["a", "b"], "deny": []}}
once = merge(base, {"permissions": {"allow": ["b", "c"]}, "tui": "dark"})
chk(once == merge(base, once), "merge is idempotent")

# the committed team file (allow empty by policy), as setup-env.sh merges it
import json  # noqa: E402

team_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "standards", "settings.json")
with open(team_path, encoding="utf-8") as team_file:
    team = json.load(team_file)
team_ask = team["permissions"]["ask"]
fresh = merge(team, {"tui": "x"})
chk(fresh["permissions"]["allow"] == [], "team file into a file with no permissions: allow stays []")
chk(fresh["permissions"]["ask"] == team_ask, "team file into a file with no permissions: every ask rule arrives")
old_grants = ["Bash(git log:*)", "Bash(gh pr view:*)", "mcp__azure-devops__wit_work_item"]
synced = merge(team, {"permissions": {"allow": old_grants}})
chk(synced["permissions"]["allow"] == old_grants, "old team grants survive the merge itself (it only adds)")
chk(all(rule in synced["permissions"]["ask"] for rule in team_ask), "old-grant file gains every ask rule")
chk(merge(team, synced) == synced, "old-grant file re-merges idempotently")

# drop_withdrawn: the one step that takes grants away
withdrawn = ["Bash(git log:*)", "Bash(gh pr view:*)"]
user = {"permissions": {"allow": ["Bash(dotnet test *)", "Bash(git log:*)", "Bash(gh pr view:*)"]}, "tui": "x"}
out, removed = drop_withdrawn(user, withdrawn)
chk(out["permissions"]["allow"] == ["Bash(dotnet test *)"], "withdrawn entries removed, personal entry kept")
chk(removed == ["Bash(git log:*)", "Bash(gh pr view:*)"], "removed entries reported in file order")
chk(out["tui"] == "x", "unrelated keys survive")
chk(user["permissions"]["allow"] == ["Bash(dotnet test *)", "Bash(git log:*)", "Bash(gh pr view:*)"],
    "input is not modified")
again, removed_again = drop_withdrawn(out, withdrawn)
chk(again == out and removed_again == [], "second pass removes nothing (idempotent)")
_, near = drop_withdrawn({"permissions": {"allow": ["bash(git log:*)", "Bash(git log:* )", "Bash(git log:*) "]}},
                         withdrawn)
chk(near == [], "near-miss entries (case, spacing) are kept: the match is exact")
for shape, label in [({}, "no permissions"), ({"permissions": None}, "null permissions"),
                     ({"permissions": {"allow": None}}, "null allow"),
                     ({"permissions": {"allow": "Bash(git log:*)"}}, "scalar allow"),
                     ({"permissions": {"deny": ["Bash(git log:*)"]}}, "no allow"), ([], "non-object settings")]:
    same, none = drop_withdrawn(shape, withdrawn)
    chk(same == shape and none == [], f"{label}: left alone, nothing removed")
_, only_ask = drop_withdrawn({"permissions": {"allow": [], "ask": ["Bash(git log:*)"]}}, withdrawn)
chk(only_ask == [], "an ask or deny rule with the same text is never touched")

# the committed withdrawn list
withdrawn_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "standards", "withdrawn-allow.json")
committed = load_withdrawn(withdrawn_path)
chk(len(committed) == len(set(committed)), "withdrawn-allow.json has no duplicates")
chk(not set(committed) & set(team["permissions"].get("allow", [])),
    "no withdrawn entry is still in the team allow list (sync would add it then remove it)")
for rule in old_grants:
    chk(rule in committed, f"withdrawn-allow.json lists the 2026-11 grant {rule}")
full, full_removed = drop_withdrawn(merge(team, {"permissions": {"allow": old_grants + ["Bash(dotnet test *)"]}}),
                                    committed)
chk(full["permissions"]["allow"] == ["Bash(dotnet test *)"] and full_removed == old_grants,
    "full sync with the committed files strips old grants and keeps personal ones")
chk(full["permissions"]["ask"] == team_ask,
    "full sync keeps every ask rule, including one whose text was once an allow entry")
chk(drop_withdrawn(merge(team, full), committed) == (full, []), "full sync re-runs without churn")

# load_withdrawn rejects a malformed file
import tempfile  # noqa: E402

for bad in ('{"allow": "x"}', '{"allow": [1]}', '["x"]', '{}'):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as tmp:
        tmp.write(bad)
    try:
        load_withdrawn(tmp.name)
        chk(False, f"load_withdrawn rejects {bad}")
    except ValueError:
        chk(True, f"load_withdrawn rejects {bad}")
    finally:
        os.remove(tmp.name)

print("---")
if fails:
    print(f"FAILED: {len(fails)} case(s)")
    raise SystemExit(1)
print("OK: all merge_settings tests pass")
