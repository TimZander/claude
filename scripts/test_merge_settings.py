#!/usr/bin/env python3
"""Unit tests for merge_settings.merge (issue #203). Run:
    python3 scripts/test_merge_settings.py
Exit 0 on pass, 1 on failure.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from merge_settings import drop_withdrawn, load_withdrawn, main, merge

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
near_allow = ["bash(git log:*)", "Bash(git log:* )", "Bash(git log:*) ", "Bash(GIT LOG:*)", "Bash(git log *)"]
near_out, near = drop_withdrawn({"permissions": {"allow": list(near_allow)}}, withdrawn)
chk(near == [] and near_out["permissions"]["allow"] == near_allow,
    "near-miss entries (case, spacing, the space form) are kept: the match is exact")
for shape, label in [({}, "no permissions"), ({"permissions": None}, "null permissions"),
                     ({"permissions": "x"}, "scalar permissions"), ({"permissions": ["x"]}, "list permissions"),
                     ({"permissions": {"allow": None}}, "null allow"),
                     ({"permissions": {"allow": "Bash(git log:*)"}}, "scalar allow"),
                     ({"permissions": {"Allow": ["Bash(git log:*)"]}}, "allow key in another case"),
                     ({"Permissions": {"allow": ["Bash(git log:*)"]}}, "permissions key in another case"),
                     ({"permissions": {"deny": ["Bash(git log:*)"]}}, "no allow"), ([], "non-object settings")]:
    same, none = drop_withdrawn(shape, withdrawn)
    chk(same == shape and none == [], f"{label}: left alone, nothing removed")
_, only_ask = drop_withdrawn({"permissions": {"allow": [], "ask": ["Bash(git log:*)"],
                                              "deny": ["Bash(gh pr view:*)"]}}, withdrawn)
chk(only_ask == [], "an ask or deny rule with the same text is never touched")
ask_user = {"permissions": {"allow": ["Bash(git log:*)"], "ask": ["Bash(git log:*)", "Bash(mine *)"],
                            "deny": ["Bash(git log:*)"]}}
ask_out, ask_removed = drop_withdrawn(ask_user, ["Bash(git log:*)"], "ask")
chk(ask_removed == ["Bash(git log:*)"] and ask_out["permissions"]["ask"] == ["Bash(mine *)"],
    "a withdrawn ask rule is removed from ask, a personal one kept")
chk(ask_out["permissions"]["allow"] == ["Bash(git log:*)"] and ask_out["permissions"]["deny"] == ["Bash(git log:*)"],
    "withdrawing an ask rule leaves allow and deny entries with the same text alone")
mixed = {"permissions": {"allow": [{"a": 1}, "Bash(git log:*)", 7, None, "Bash(dotnet test *)"]}}
mixed_out, mixed_removed = drop_withdrawn(mixed, withdrawn)
chk(mixed_out["permissions"]["allow"] == [{"a": 1}, 7, None, "Bash(dotnet test *)"]
    and mixed_removed == ["Bash(git log:*)"], "non-string allow items stay in place and are never reported")
dup_out, dup_removed = drop_withdrawn({"permissions": {"allow": ["Bash(git log:*)", "x", "Bash(git log:*)"]}},
                                      withdrawn)
chk(dup_out["permissions"]["allow"] == ["x"] and dup_removed == ["Bash(git log:*)", "Bash(git log:*)"],
    "every copy of a withdrawn entry is removed and reported")
empty_in = {"permissions": {"allow": ["Bash(git log:*)"]}}
empty_out, empty_removed = drop_withdrawn(empty_in, [])
chk(empty_out is empty_in and empty_removed == [], "an empty withdrawn list is a no-op")
team_snapshot = json.dumps(team, sort_keys=True)
user_obj = {"permissions": {"allow": ["Bash(git log:*)", "Bash(dotnet test *)"]}, "extra": {"k": ["v"]}}
user_snapshot = json.dumps(user_obj, sort_keys=True)
drop_withdrawn(merge(team, user_obj), withdrawn)
drop_withdrawn(merge({"permissions": None}, user_obj), withdrawn)
chk(json.dumps(user_obj, sort_keys=True) == user_snapshot and json.dumps(team, sort_keys=True) == team_snapshot,
    "merge then drop never modifies the caller's team or user objects")

# the committed withdrawn list
here = os.path.dirname(os.path.abspath(__file__))
withdrawn_path = os.path.join(here, "..", "standards", "withdrawn-allow.json")
committed = load_withdrawn(withdrawn_path)
chk(len(committed) == len(set(committed)), "withdrawn-allow.json has no duplicates")
chk(not set(committed) & set(team["permissions"].get("allow", [])),
    "no withdrawn entry is still in the team allow list (sync would add it then remove it)")
# Append-only: the first entries are pinned, so deleting, editing or reordering
# one fails here. New entries go at the end and leave this check alone.
import hashlib  # noqa: E402

PINNED_COUNT = 105
PINNED_SHA256 = "bfd189072a10644c34fe47d2879e94fde7518281a462a5076aa95592e7791382"
chk(len(committed) >= PINNED_COUNT, f"withdrawn-allow.json keeps at least its {PINNED_COUNT} pinned entries")
pinned_digest = hashlib.sha256("\n".join(committed[:PINNED_COUNT]).encode("utf-8")).hexdigest()
chk(pinned_digest == PINNED_SHA256,
    "the pinned first entries of withdrawn-allow.json are unchanged (append new ones at the end)")
committed_ask = load_withdrawn(withdrawn_path, "ask")
PINNED_ASK = [
    "Bash(git * --output*)",
    "Bash(git blame *--con*)",
    "Bash(git * blame *--con*)",
    "Bash(git config *--file*)",
    "Bash(git config -f*)",
    "Bash(git config * -f*)",
    "Bash(git config *--blob*)",
    "Bash(git *--no-index*)",
    "Bash(git *--ext-diff*)",
    "Bash(git *--textconv*)",
    "Bash(az *--org*)",
    "Bash(az *boards *)",
    "Bash(az *repos *)",
    "Bash(az *pipelines *)",
    "Bash(az *devops *)",
    "Bash(az *artifacts *)",
    "Bash(gh *://*)",
    "Bash(gh *git@*)",
    "Bash(gh *-R*/*/*)",
    "Bash(gh *--repo*/*/*)",
    "Bash(gh repo view */*/*)",
    "Bash(git *push *-fu*)",
    "Bash(git *push *--mirror*)",
    "Bash(git *push *--delete*)",
    "Bash(git *push *--no-verify*)",
    "Bash(git *push *-uf*)",
]
chk(committed_ask[:len(PINNED_ASK)] == PINNED_ASK,
    "the first withdrawn ask rules are unchanged (append new ones at the end)")
chk(len(committed_ask) == len(set(committed_ask)), "the withdrawn ask list has no duplicates")
chk(not set(committed_ask) & set(team_ask), "no withdrawn ask rule is still in the team ask list")
for rule in old_grants:
    chk(rule in committed, f"withdrawn-allow.json lists the 2026-11 grant {rule}")
full, full_removed = drop_withdrawn(merge(team, {"permissions": {"allow": old_grants + ["Bash(dotnet test *)"]}}),
                                    committed)
chk(full["permissions"]["allow"] == ["Bash(dotnet test *)"] and full_removed == old_grants,
    "full sync with the committed files strips old grants and keeps personal ones")
chk(full["permissions"]["ask"] == team_ask,
    "full sync keeps every ask rule, including one whose text was once an allow entry")
chk(drop_withdrawn(merge(team, full), committed) == (full, []), "full sync re-runs without churn")

# load_withdrawn against the cases shared with Read-WithdrawnGrants
import tempfile  # noqa: E402

with open(os.path.join(here, "fixtures", "withdrawn-lists.json"), encoding="utf-8") as fixture_file:
    shared_cases = json.load(fixture_file)["cases"]
scratch = tempfile.mkdtemp()
for case in shared_cases:
    case_path = os.path.join(scratch, "list.json")
    with open(case_path, "w", encoding="utf-8", newline="") as case_file:
        case_file.write(case["content"])
    for key, expected in (("allow", case.get("entries")), ("ask", case.get("askEntries", []))):
        try:
            got = load_withdrawn(case_path, key)
            chk(case["valid"] and got == expected, f"load_withdrawn {key}: {case['name']}")
        except ValueError:
            chk(not case["valid"], f"load_withdrawn {key}: {case['name']}")
missing_path = os.path.join(scratch, "missing.json")
try:
    load_withdrawn(missing_path)
    chk(False, "load_withdrawn: a missing file raises OSError")
except OSError:
    chk(True, "load_withdrawn: a missing file raises OSError")

# main(): the CLI scripts/sync-settings.sh calls
import contextlib  # noqa: E402
import io  # noqa: E402


def run_main(args):
    out_buf, err_buf = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out_buf), contextlib.redirect_stderr(err_buf):
        code = main(args)
    return code, out_buf.getvalue(), err_buf.getvalue()


def write_scratch(name, text):
    path = os.path.join(scratch, name)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    return path


team_file = os.path.join(here, "..", "standards", "settings.json")
keep_hint = ("To keep a grant as your own rule, re-add it as an exact command, e.g. Bash(git log --oneline -20). "
             "A trailing * would also allow flags that write files, such as --output, "
             "and an allow rule skips the auto-mode classifier.")
with open(os.path.join(here, "Sync-TeamSettings.ps1"), encoding="utf-8-sig") as f:
    chk(keep_hint in f.read(), "Sync-TeamSettings.ps1 prints the same keep hint")
user_file = write_scratch("user.json", json.dumps(
    {"permissions": {"allow": ["Bash(gh pr view:*)", "Bash(dotnet test *)", "Bash(git log:*)"]}}))
list_file = write_scratch("withdrawn.json", json.dumps({"allow": ["Bash(git log:*)", "Bash(gh pr view:*)"]}))
code, out, err = run_main([team_file, user_file, list_file])
result = json.loads(out)
chk(code == 0 and result["permissions"]["allow"] == ["Bash(dotnet test *)"], "main: merges and removes, exit 0")
chk(err.splitlines() == ["removed withdrawn team grant: Bash(gh pr view:*)",
                         "removed withdrawn team grant: Bash(git log:*)", keep_hint],
    "main: reports each removal in file order on stderr, with the keep hint")
chk("removed withdrawn" not in out, "main: removal lines never reach stdout (the written file)")
quiet_user = write_scratch("quiet.json", json.dumps({"permissions": {"allow": ["Bash(dotnet test *)"]}}))
code, out, err = run_main([team_file, quiet_user, list_file])
chk(code == 0 and err == "", "main: nothing removed, nothing printed to stderr")
ask_text = "Bash(git config -f*)"
ask_user_file = write_scratch("ask-user.json", json.dumps(
    {"permissions": {"allow": ["Bash(git log:*)"], "ask": [ask_text, "Bash(mine *)"]}}))
ask_list = write_scratch("ask-list.json", json.dumps({"allow": ["Bash(git log:*)"], "ask": [ask_text]}))
code, out, err = run_main([team_file, ask_user_file, ask_list])
result = json.loads(out)
chk(code == 0 and result["permissions"]["allow"] == [] and result["permissions"]["ask"] == team_ask + ["Bash(mine *)"],
    "main: removes withdrawn allow and ask entries in one run, keeps every current and personal ask rule")
chk(err.splitlines() == ["removed withdrawn team grant: Bash(git log:*)",
                         f"removed withdrawn team ask rule: {ask_text}", keep_hint],
    "main: reports a removed ask rule as an ask rule")
ask_only_user = write_scratch("ask-only.json", json.dumps({"permissions": {"allow": [], "ask": [ask_text]}}))
code, out, err = run_main([team_file, ask_only_user, ask_list])
chk(code == 0 and err.splitlines() == [f"removed withdrawn team ask rule: {ask_text}"],
    "main: a removed ask rule alone prints no hint about allow entries")
cross = committed_ask[0]
every_user = write_scratch("every.json", json.dumps(
    {"permissions": {"allow": [cross, "Bash(git log:*)"], "ask": committed_ask + team_ask + ["Bash(mine *)"]}}))
code, out, err = run_main([team_file, every_user, withdrawn_path])
result = json.loads(out)
chk(code == 0 and result["permissions"]["ask"] == team_ask + ["Bash(mine *)"],
    "main: the committed list removes every withdrawn ask rule and nothing else")
chk(result["permissions"]["allow"] == [cross], "main: an allow entry with a withdrawn ask rule's text is kept")
chk([x for x in err.splitlines() if "ask rule" in x] == [f"removed withdrawn team ask rule: {x}" for x in committed_ask],
    "main: every removed ask rule is reported, in file order")
resynced = write_scratch("resynced.json", out)
code, out_again, err = run_main([team_file, resynced, withdrawn_path])
chk(code == 0 and out_again == out and err == "", "main: a second sync after ask removals changes and reports nothing")
bad_list = write_scratch("bad.json", '{"allow": "x"}')
bad_ask_list = write_scratch("bad-ask.json", '{"allow": ["Bash(git log:*)"], "ask": "x"}')
for label, list_arg in [("malformed", bad_list), ("malformed ask", bad_ask_list), ("missing", missing_path)]:
    code, out, err = run_main([team_file, user_file, list_arg])
    result = json.loads(out)
    chk(code == 3, f"main: {label} withdrawn list exits 3")
    chk(result["permissions"]["ask"] == team_ask, f"main: {label} withdrawn list still delivers every ask rule")
    chk("Bash(git log:*)" in result["permissions"]["allow"], f"main: {label} withdrawn list removes nothing")
    chk(err.startswith("warning: could not read the withdrawn-grants list"),
        f"main: {label} withdrawn list is named in the warning")
bad_user = write_scratch("bad-user.json", "{not json")
code, out, err = run_main([team_file, bad_user, list_file])
chk(code == 1 and out == "" and err.startswith("error reading/parsing settings"),
    "main: unreadable user settings exits 1 with nothing on stdout")
for args in ([], [team_file, user_file], [team_file, user_file, list_file, list_file]):
    code, out, err = run_main(args)
    chk(code == 2 and out == "" and err.startswith("usage:"), f"main: {len(args)} arguments is a usage error")

print("---")
if fails:
    print(f"FAILED: {len(fails)} case(s)")
    raise SystemExit(1)
print("OK: all merge_settings tests pass")
