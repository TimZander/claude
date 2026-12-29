#!/usr/bin/env python3
"""Unit tests for validate-settings.py, the guard on what the team settings
file may grant, and for the Bash rule matcher in allowlist_common.py that
models how Claude Code applies those rules. Run:
    python3 standards/test-validate-settings.py     (python / py on Windows)
"""
from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
_spec = importlib.util.spec_from_file_location("validate_settings", HERE / "validate-settings.py")
vs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(vs)

from allowlist_common import bash_rule_matches  # noqa: E402


def run_validator(*argv) -> tuple[int, str]:
    """Run main() with the given arguments; return (exit code, printed output)."""
    out = io.StringIO()
    saved = sys.argv
    sys.argv = ["validate-settings.py", *map(str, argv)]
    try:
        with contextlib.redirect_stdout(out):
            rc = vs.main()
    finally:
        sys.argv = saved
    return rc, out.getvalue()


def committed_settings() -> dict:
    return json.loads((HERE / "settings.json").read_text(encoding="utf-8"))


# Ask rules the team file has shipped. Append new ones; never edit or delete a
# line, even when a rule is withdrawn. (Rules withdrawn before this list began are
# pinned in scripts/test_merge_settings.py.)
SHIPPED_ASK = (
    "Bash(git config *url*)",
    "Bash(git config *--list*)",
    "Bash(git config -l*)",
    "Bash(git config * -l*)",
    "Bash(gh auth status *t*)",
    "mcp__azure-devops__wit_get_work_item_attachment",
    "mcp__azure-devops__wit_work_item_attachment",
    "Bash(git *push *--force*)",
    "Bash(git *push -f*)",
    "Bash(git *push * -f*)",
    "Bash(git *push *-uf*)",
    "Bash(git *push *-fu*)",
    "Bash(git *push *+*)",
    "Bash(git *push *--mirror*)",
    "Bash(git *push *--delete*)",
    "Bash(git *push -d*)",
    "Bash(git *push * -d*)",
    "Bash(git *push *--no-verify*)",
    "Bash(git *commit *--am*)",
    "Bash(git config list *)",
    "Bash(git -* config list)",
    "Bash(git -* config list *)",
    "Bash(git -* config *--list*)",
    "Bash(git -* config -l*)",
    "Bash(git -* config --* -l*)",
    "Bash(git *credential fill*)",
    "Bash(gh auth token*)",
    "Bash(az account get-access-token*)",
    "Bash(git *push* -uf*)",
    "Bash(git *push* -qf*)",
    "Bash(git *push* -vf*)",
    "Bash(git *push *--mi*)",
    "Bash(git *push* --m *)",
    "Bash(git *push *--del*)",
    "Bash(git *push *--pru*)",
    "Bash(git *push * :*/*)",
    "Bash(git *push * ':*/*)",
    "Bash(git *push * \":*/*)",
    "Bash(git *push *--no-veri*)",
    "Bash(git commit -n*)",
    "Bash(git -* commit -n -*)",
    "Bash(git -* commit -nm*)",
    "Bash(git *commit *--no-veri*)",
)


class ValidatorTestCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.path = Path(self._tmp.name) / "settings.json"

    def validate(self, settings) -> tuple[int, str]:
        self.path.write_text(json.dumps(settings), encoding="utf-8")
        return run_validator(self.path)

    def validate_allow(self, *allow, ask=(), deny=()) -> tuple[int, str]:
        """Validate a file with the given allow rules plus every POLICY_ASK rule."""
        settings = {"permissions": {"allow": list(allow),
                                    "ask": list(vs.POLICY_ASK) + list(ask),
                                    "deny": list(deny)}}
        return self.validate(settings)


class MainTests(ValidatorTestCase):
    def test_main_committedSettings_passes(self):
        exit_ok = 0
        # Arrange
        path = HERE / "settings.json"
        # Act
        rc, out = run_validator(path)
        # Assert
        self.assertEqual(exit_ok, rc, out)

    def test_main_noArgument_validatesCommittedSettings(self):
        exit_ok = 0
        # Arrange: no path argument, as CI runs it
        # Act
        rc, out = run_validator()
        # Assert
        self.assertEqual(exit_ok, rc, out)
        self.assertIn("allow entries checked", out)

    def test_main_missingFile_fails(self):
        exit_fail = 1
        # Arrange
        path = Path(self._tmp.name) / "absent.json"
        # Act
        rc, out = run_validator(path)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("cannot read/parse", out)

    def test_main_invalidJson_fails(self):
        exit_fail = 1
        # Arrange
        self.path.write_text("{ not json", encoding="utf-8")
        # Act
        rc, out = run_validator(self.path)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("cannot read/parse", out)

    def test_main_invalidUtf8_failsWithMessage(self):
        exit_fail = 1
        # Arrange
        self.path.write_bytes(b'{"permissions": {"allow": ["\xe9"]}}')
        # Act
        rc, out = run_validator(self.path)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("cannot read/parse", out)

    def test_main_duplicateKey_fails(self):
        exit_fail = 1
        # Arrange: a reader that keeps the first key would see the dangerous mode
        self.path.write_text('{"permissions": {"defaultMode": "bypassPermissions"}, '
                             '"permissions": {"allow": []}}', encoding="utf-8")
        # Act
        rc, out = run_validator(self.path)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("duplicate key 'permissions'", out)

    def test_main_validMix_summaryCountsEachType(self):
        exit_ok = 0
        policy_count = len(vs.POLICY_ASK)
        # Arrange
        allow = ["Bash(git status:*)", "Bash(az account show:*)", "mcp__newrelic__get_entity"]
        # Act
        rc, out = self.validate_allow(*allow)
        # Assert
        self.assertEqual(exit_ok, rc, out)
        self.assertIn(f"3 allow entries checked (2 Bash, 1 MCP, 0 path), {policy_count} ask, 0 deny", out)

    def test_main_rejectedEntry_isNotReportedAsChecked(self):
        exit_fail = 1
        # Arrange
        allow = ["Bash(git status:*)", "Bash(sort -o /etc/passwd"]
        # Act
        rc, out = self.validate_allow(*allow)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertNotIn("allow entries checked", out)


class StructureTests(ValidatorTestCase):
    def test_checkStructure_bypassPermissionsDefaultMode_fails(self):
        exit_fail = 1
        # Arrange
        settings = {"permissions": {"defaultMode": "bypassPermissions", "allow": []}}
        # Act
        rc, out = self.validate(settings)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("'permissions.defaultMode' is not allowed", out)

    def test_checkStructure_additionalDirectories_fails(self):
        exit_fail = 1
        # Arrange
        settings = {"permissions": {"additionalDirectories": ["/"], "allow": []}}
        # Act
        rc, out = self.validate(settings)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("'permissions.additionalDirectories' is not allowed", out)

    def test_checkStructure_codeRunningTopLevelKeys_fail(self):
        exit_fail = 1
        # Arrange
        cases = {"hooks": {"SessionStart": []}, "env": {"ANTHROPIC_BASE_URL": "x"},
                 "apiKeyHelper": "x", "statusLine": {"type": "command"}}
        for key, value in cases.items():
            with self.subTest(key=key):
                # Act
                rc, out = self.validate({key: value, "permissions": {"allow": []}})
                # Assert
                self.assertEqual(exit_fail, rc)
                self.assertIn(f"top-level key '{key}' is not allowed", out)

    def test_checkStructure_schemaKey_isAllowed(self):
        # Arrange
        settings = {"$schema": "https://json.schemastore.org/claude-code-settings.json",
                    "permissions": {"allow": []}}
        # Act
        violations = vs.check_structure(settings)
        # Assert
        self.assertEqual([], violations)

    def test_checkStructure_attributionEmptyStringsOrFalse_isAllowed(self):
        # Arrange
        for attribution in ({"commit": "", "pr": ""}, False):
            with self.subTest(attribution=attribution):
                # Act
                violations = vs.check_structure({"attribution": attribution})
                # Assert
                self.assertEqual([], violations)

    def test_checkStructure_badAttribution_reportsWhy(self):
        # Arrange
        cases = {
            "unknown key": ({"commit": "", "sessionUrl": True}, "'attribution.sessionUrl' is not allowed"),
            "commit not a string": ({"commit": 1}, "'attribution.commit' must be a string"),
            "pr not a string": ({"pr": None}, "'attribution.pr' must be a string"),
            "string": ("none", "'attribution' must be an object or false"),
            "true": (True, "'attribution' must be an object or false"),
        }
        for name, (attribution, expected) in cases.items():
            with self.subTest(name=name):
                # Act
                violations = vs.check_structure({"attribution": attribution})
                # Assert
                self.assertTrue(any(expected in v for v in violations), violations)

    def test_checkStructure_topLevelNotObject_fails(self):
        # Arrange
        for data in ([], "x", 1):
            with self.subTest(data=data):
                # Act
                violations = vs.check_structure(data)
                # Assert
                self.assertEqual(["top level is not a JSON object"], violations)

    def test_main_permissionsNotObject_fails(self):
        exit_fail = 1
        # Arrange
        for permissions in ([], "x", None):
            with self.subTest(permissions=permissions):
                # Act
                rc, out = self.validate({"permissions": permissions})
                # Assert
                self.assertEqual(exit_fail, rc)
                self.assertIn("'permissions' is not an object", out)

    def test_checkStructure_ruleListNotAList_fails(self):
        # Arrange
        for key in ("allow", "ask", "deny"):
            with self.subTest(key=key):
                # Act
                violations = vs.check_structure({"permissions": {key: "Bash(git status:*)"}})
                # Assert
                self.assertIn(f"'permissions.{key}' is not a list", violations)

    def test_main_emptyOrMissingAllow_passes(self):
        exit_ok = 0
        policy_count = len(vs.POLICY_ASK)
        # Arrange: the committed state is an empty allow list; a missing key means the same
        cases = {"empty": {"allow": [], "ask": list(vs.POLICY_ASK)},
                 "missing": {"ask": list(vs.POLICY_ASK)}}
        for name, permissions in cases.items():
            with self.subTest(case=name):
                # Act
                rc, out = self.validate({"permissions": permissions})
                # Assert
                self.assertEqual(exit_ok, rc, out)
                self.assertIn(f"0 allow entries checked (0 Bash, 0 MCP, 0 path), {policy_count} ask", out)

    def test_main_nullAllow_fails(self):
        exit_fail = 1
        # Arrange
        settings = {"permissions": {"allow": None, "ask": list(vs.POLICY_ASK)}}
        # Act
        rc, out = self.validate(settings)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("'permissions.allow' is not a list", out)


class AllowEntryTests(ValidatorTestCase):
    def test_checkAllowEntry_notANonEmptyString_isInvalid(self):
        # Arrange
        for entry in (1, None, ""):
            with self.subTest(entry=entry):
                # Act
                kind, reason = vs.check_allow_entry(entry)
                # Assert
                self.assertEqual(("invalid", "not a non-empty string"), (kind, reason))

    def test_checkAllowEntry_unparseableBash_fails(self):
        # Arrange
        for entry in ("Bash(sort -o /etc/passwd", "Bash()", "Bash(:*)"):
            with self.subTest(entry=entry):
                # Act
                _, reason = vs.check_allow_entry(entry)
                # Assert
                self.assertEqual("unparseable Bash rule", reason)

    def test_checkAllowEntry_writeRule_explainsItIsIgnored(self):
        # Arrange
        entry = "Write(/tmp/pastedlog-*)"
        # Act
        _, reason = vs.check_allow_entry(entry)
        # Assert
        self.assertIn("ignores Write(...)", reason)

    def test_checkAllowEntry_unvettedRuleTypes_fail(self):
        # Arrange
        for entry in ("Read(//**)", "WebFetch(domain:example.com)", "Glob(**)", "Agent"):
            with self.subTest(entry=entry):
                # Act
                _, reason = vs.check_allow_entry(entry)
                # Assert
                self.assertIn("rule type this guard cannot vet", reason)

    def test_checkAllowEntry_anyEditRule_failsWhileNoneIsReviewed(self):
        # Arrange: includes the two scratch rules this change dropped
        for entry in ("Edit(**)", "Edit(//tmp/pastedlog-*)", "Edit(.claude-scratch/**)"):
            with self.subTest(entry=entry):
                # Act
                _, reason = vs.check_allow_entry(entry)
                # Assert
                self.assertIn("KNOWN_SAFE_PATH_RULES", reason)

    def test_checkAllowEntry_ghAuthStatusExact_passes(self):
        # Arrange
        entry = "Bash(gh auth status)"
        # Act
        _, reason = vs.check_allow_entry(entry)
        # Assert
        self.assertIsNone(reason)

    def test_checkAllowEntry_ghAuthStatusWithWildcardOrArguments_fails(self):
        # Arrange
        for entry in ("Bash(gh auth status:*)", "Bash(gh auth status *)", "Bash(gh auth status -t)",
                      "Bash(gh auth status --show-token)", "Bash(gh auth status -h github.com:*)",
                      "Bash(GH auth status -t)"):
            with self.subTest(entry=entry):
                # Act
                _, reason = vs.check_allow_entry(entry)
                # Assert
                self.assertIn("show-token", reason)


class BashTests(unittest.TestCase):
    def test_checkBash_everyWriteCapableKey_isRejectedExactAndAsPrefix(self):
        # Arrange: some keys hit an earlier, more specific reason; any reason is a rejection
        for key in vs.WRITE_CAPABLE:
            with self.subTest(key=key):
                # Act
                reason = vs.check_bash(key)
                # Assert
                self.assertIsNotNone(reason)

    def test_checkBash_issue206Commands_areRejected(self):
        # Arrange
        for cmd in ("git difftool", "gh auth", "az pipelines", "sed", "find", "awk",
                    "git format-patch", "git cherry-pick", "git fetch", "pwsh"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIsNotNone(reason)

    def test_checkBash_azDevopsExtensionRead_isRejectedForRemoteDetection(self):
        # Arrange
        for cmd in ("az boards work-item show", "az boards query", "az repos pr show",
                    "az repos pr list", "az pipelines runs list", "az devops project list",
                    "az artifacts universal download"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn("--detect false", reason)

    def test_checkBash_azCoreRead_isAllowed(self):
        # Arrange
        for cmd in ("az account show", "az account list", "az extension list", "az version"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIsNone(reason)

    def test_checkBash_familyRootOrGlobalOption_isRejected(self):
        # Arrange
        cases = {"git": "bare command-family root", "git -C": "global option", "git -c": "global option",
                 "git --no-pager": "global option", "git -P log": "global option", "gh -R": "global option"}
        for cmd, expected in cases.items():
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn(expected, reason)

    def test_checkBash_versionFlags_areAllowed(self):
        # Arrange
        for cmd in vs.GLOBAL_OPTION_OK:
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIsNone(reason)

    def test_checkBash_caseOrPathOrExeVariant_isRejected(self):
        # Arrange
        for cmd in ("SORT", "Python", "python.exe", "cmd.exe", "powershell.exe", "/usr/bin/sort",
                    "C:\\Windows\\System32\\cmd.exe", "Git push"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIsNotNone(reason)

    def test_checkBash_wildcardInsideRule_isRejected(self):
        # Arrange
        for cmd in ("git c*", "git * status", "*"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn("wildcard inside the rule", reason)

    def test_checkBash_shortNonWordPrefix_isAllowedBecauseMatchingIsWordBounded(self):
        # Arrange: `Bash(git c:*)` means `git c *`, which never matches `git commit`
        for cmd in ("git c", "az v"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIsNone(reason)
                self.assertFalse(bash_rule_matches(f"Bash({cmd}:*)", "git commit -m x"))

    def test_checkBash_gitReadWithAnUnsafeFlag_isRejected(self):
        # Arrange: an allow rule cannot exclude --output, --file and the like
        cases = {"git log": "--output", "git diff --stat": "--output", "git show": "--textconv",
                 "git rev-list": "--output", "git shortlog": "--output", "git diff-tree": "--output",
                 "git diff-index": "--output", "git diff-files": "--output", "git range-diff": "--output",
                 "git whatchanged": "--output", "git blame": "--contents", "git blame a.txt": "--contents",
                 "git config --get": "--file", "git config --get-all": "--file",
                 "git config --get user.email": "--file", "git log --oneline -20": "--output"}
        for cmd, expected in cases.items():
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn(expected, reason or "")

    def test_checkBash_ghRead_isRejectedBecauseItCanNameAnyHost(self):
        # Arrange
        for cmd in ("gh pr view", "gh pr", "gh repo view", "gh run view 5", "gh issue list", "gh search issues"):
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn("any host", reason or "")

    def test_checkBash_gitConfigListOrRegexp_isRejectedAsDisclosure(self):
        # Arrange
        cases = {"git config --list": "credentials", "git config --get-regexp": "dumps the whole config"}
        for cmd, expected in cases.items():
            with self.subTest(cmd=cmd):
                # Act
                reason = vs.check_bash(cmd)
                # Assert
                self.assertIn(expected, reason)


class CommittedSettingsTests(unittest.TestCase):
    def test_committedSettings_allowList_isEmpty(self):
        # Arrange: team policy - an allow rule would skip the auto-mode classifier
        permissions = committed_settings()["permissions"]
        # Act
        allow = permissions.get("allow", [])
        # Assert
        self.assertEqual([], allow)

    def test_committedSettings_everyShippedAskRule_isCurrentOrWithdrawn(self):
        # Arrange: a rule that is removed or reworded without its old text going
        # into withdrawn-allow.json stays on every machine that has it
        withdrawn = json.loads((HERE / "withdrawn-allow.json").read_text(encoding="utf-8"))["ask"]
        ask = committed_settings()["permissions"]["ask"]
        # Act
        lost = [rule for rule in SHIPPED_ASK if rule not in ask and rule not in withdrawn]
        # Assert
        self.assertEqual([], lost, "append each to the ask list in withdrawn-allow.json")

    def test_committedSettings_everyAskRule_isListedAsShipped(self):
        # Arrange
        ask = committed_settings()["permissions"]["ask"]
        # Act
        unlisted = [rule for rule in ask if rule not in SHIPPED_ASK]
        # Assert
        self.assertEqual([], unlisted, "append each new rule to SHIPPED_ASK")

    def test_committedSettings_everyAskRule_isInPolicyAsk(self):
        # Arrange: a committed ask rule outside POLICY_ASK could be deleted with a green build
        ask = committed_settings()["permissions"]["ask"]
        # Act
        unguarded = [rule for rule in ask if rule not in vs.POLICY_ASK]
        # Assert
        self.assertEqual([], unguarded)

    def test_policyAsk_withdrawnAskRules_areNotRequired(self):
        # Arrange: a rule in both would be demanded by CI and removed by the sync
        withdrawn = json.loads((HERE / "withdrawn-allow.json").read_text(encoding="utf-8"))["ask"]
        # Act
        conflicting = [rule for rule in withdrawn if rule in vs.POLICY_ASK]
        # Assert
        self.assertEqual([], conflicting)


class PolicyAskTests(ValidatorTestCase):
    def test_main_anyPolicyRuleMissing_fails(self):
        exit_fail = 1
        for rule, reason in vs.POLICY_ASK.items():
            with self.subTest(rule=rule):
                # Arrange
                settings = committed_settings()
                settings["permissions"]["ask"].remove(rule)
                # Act
                rc, out = self.validate(settings)
                # Assert
                self.assertEqual(exit_fail, rc)
                self.assertIn(reason, out)


class AskDenyShapeTests(ValidatorTestCase):
    def test_main_policyRuleInDeny_satisfies(self):
        exit_ok = 0
        # Arrange
        in_deny, *in_ask = vs.POLICY_ASK
        settings = {"permissions": {"allow": [], "ask": in_ask, "deny": [in_deny]}}
        # Act
        rc, out = self.validate(settings)
        # Assert
        self.assertEqual(exit_ok, rc, out)

    def test_main_malformedAskOrDenyEntry_fails(self):
        exit_fail = 1
        for key in ("ask", "deny"):
            for entry in ("Bash(git log", "", 1, {}, "Bash(x)\n", "Bash(a) Bash(b)", "Bash(a(b))"):
                with self.subTest(key=key, entry=entry):
                    # Arrange
                    extra = {key: [entry]}
                    # Act
                    rc, out = self.validate_allow("Bash(git status:*)", **extra)
                    # Assert
                    self.assertEqual(exit_fail, rc)
                    self.assertIn("not a well-formed permission rule", out)

    def test_main_writeRuleInAskOrDeny_fails(self):
        exit_fail = 1
        for key in ("ask", "deny"):
            with self.subTest(key=key):
                # Arrange
                extra = {key: ["Write(/etc/**)"]}
                # Act
                rc, out = self.validate_allow("Bash(git status:*)", **extra)
                # Assert
                self.assertEqual(exit_fail, rc)
                self.assertIn("ignores Write(...)", out)

    def test_main_askRuleEndingInColonStarAfterWildcard_fails(self):
        exit_fail = 1
        # Arrange: meant as "contains ' :'", but a trailing :* is the prefix suffix
        ask = ["Bash(git *push * :*)"]
        # Act
        rc, out = self.validate_allow("Bash(git status:*)", ask=ask)
        # Assert
        self.assertEqual(exit_fail, rc)
        self.assertIn("trailing `:*` is read as the prefix suffix", out)

    def test_main_wellFormedAskEntries_pass(self):
        exit_ok = 0
        # Arrange
        ask = ["mcp__azure-devops__wit_update_work_item", "mcp__server__*", "WebFetch", "Edit(//etc/**)"]
        # Act
        rc, out = self.validate_allow("Bash(git status:*)", ask=ask)
        # Assert
        self.assertEqual(exit_ok, rc, out)


class McpTests(unittest.TestCase):
    def test_checkMcp_wildcard_isRejectedAsWildcard(self):
        # Arrange
        entry = "mcp__azure-devops__*"
        # Act
        reason = vs.check_mcp(entry)
        # Assert
        self.assertIn("wildcard MCP grant", reason)

    def test_checkMcp_unreviewedTool_isRejected(self):
        # Arrange
        for entry in ("mcp__azure-devops__wit_get_something_new",
                      "mcp__azure-devops__wit_get_work_item_attachment",
                      "mcp__azure-devops__wit_update_work_item",
                      "mcp__azure-devops__wit_work_item_write",
                      "mcp__azure-devops__wit_work_item_comment_write",
                      "mcp__azure-devops__wit_work_item_link_write",
                      "mcp__azure-devops__repo_pull_request_write",
                      "mcp__azure-devops__pipelines_write",
                      "mcp__azure-devops__wit_backlog",
                      "mcp__azure-devops__wit_work_item_attachment"):
            with self.subTest(entry=entry):
                # Act
                reason = vs.check_mcp(entry)
                # Assert
                self.assertIn("KNOWN_SAFE_MCP", reason)

    def test_checkMcp_mutatingNameAddedToReviewedSet_isFlagged(self):
        # Arrange
        for entry in ("mcp__azure-devops__wit_update_work_item",
                      "mcp__azure-devops__wit_work_item_write",
                      "mcp__azure-devops__wit_work_item_comment_write",
                      "mcp__azure-devops__wit_work_items_link",
                      "mcp__azure-devops__repo_pull_request_write",
                      "mcp__azure-devops__repo_pull_request_thread_write",
                      "mcp__azure-devops__repo_file_write",
                      "mcp__azure-devops__pipelines_write",
                      "mcp__azure-devops__wit_backlog",
                      "mcp__azure-devops__wit_work_item_attachment_link",
                      "mcp__azure-devops__wit_work_item_attachment_upload"):
            with self.subTest(entry=entry):
                with mock.patch.object(vs, "KNOWN_SAFE_MCP", vs.KNOWN_SAFE_MCP | {entry}):
                    # Act
                    reason = vs.check_mcp(entry)
                # Assert
                self.assertIsNotNone(reason)
                self.assertIn("looks mutating", reason)

    def test_checkMcp_legacyBacklogReadTools_areNotFlaggedByWitBacklogPattern(self):
        # Arrange
        for entry in ("mcp__azure-devops__wit_list_backlogs",
                      "mcp__azure-devops__wit_list_backlog_work_items"):
            with self.subTest(entry=entry):
                with mock.patch.object(vs, "KNOWN_SAFE_MCP", vs.KNOWN_SAFE_MCP | {entry}):
                    # Act
                    reason = vs.check_mcp(entry)
                # Assert
                self.assertIsNone(reason)

    def test_checkMcp_witWorkItem_passes(self):
        # Arrange
        entry = "mcp__azure-devops__wit_work_item"
        # Act
        reason = vs.check_mcp(entry)
        # Assert
        self.assertIsNone(reason)

    def test_checkMcp_everyReviewedTool_passes(self):
        # Arrange
        reviewed = sorted(vs.KNOWN_SAFE_MCP)
        # Act
        reasons = {entry: vs.check_mcp(entry) for entry in reviewed}
        # Assert
        self.assertTrue(reasons)
        for entry, reason in reasons.items():
            with self.subTest(entry=entry):
                self.assertIsNone(reason)


class RuleMatcherTests(unittest.TestCase):
    def test_bashRuleMatches_documentedSemantics(self):
        # Arrange: (rule, command, expected) from the Claude Code permissions docs
        cases = [
            ("Bash(git log *)", "git log", True),
            ("Bash(git log *)", "git log --oneline", True),
            ("Bash(git log:*)", "git log --oneline", True),
            ("Bash(git log:*)", "git log", True),
            ("Bash(git log:*)", "git logs", False),
            ("Bash(git * log *)", "git -C . log", False),
            ("Bash(git *commit *--am*)", "git commit -m 'a\nb' --amend", True),
            ("Bash(ls *)", "lsof", False),
            ("Bash(ls*)", "lsof", True),
            ("Bash(git * main)", "git push origin main", True),
            ("Bash(git log *--output*)", "git log", False),
            ("Bash(gh auth status)", "gh auth status -t", False),
            ("mcp__x__y", "mcp__x__y", False),
        ]
        for rule, command, expected in cases:
            with self.subTest(rule=rule, command=command):
                # Act
                matched = bash_rule_matches(rule, command)
                # Assert
                self.assertEqual(expected, matched)


class CommittedAskRuleTests(unittest.TestCase):
    def setUp(self):
        self.ask = [r for r in committed_settings()["permissions"]["ask"] if r.startswith("Bash(")]

    def prompts(self, command: str) -> bool:
        return any(bash_rule_matches(rule, command) for rule in self.ask)

    def test_askRules_dangerousCommandForms_prompt(self):
        # Arrange
        commands = [
            "git config --get remote.origin.url",
            "git config --list", "git config -l", "git config --global --list", "git config --global -l",
            "gh auth status -t", "gh auth status --show-token", "gh auth status -ht",
            "git push --force", "git push --force-with-lease origin x", "git push -f",
            "git push origin -f", "git push -uf origin x", "git push origin +main",
            'git push o "+HEAD:x"', "git push --mirror", "git push origin --delete x",
            "git push -d origin x", "git push origin -d x", "git push --no-verify origin main",
            "git -C . push --force", "git commit --amend", "git commit --am -m x",
            "git commit -a --amend --no-edit", "git -C . commit --amend",
            "git push -fu origin x", "git push origin -fu", "git push -qf origin x", "git push -qfu origin x",
            "git push -vf origin x", "git push --mirr origin", "git push --del origin x",
            "git push --prune origin", "git push --pru origin", "git push origin :branches/12-x",
            "git push origin :refs/heads/x", "git push --no-veri origin x", "git -C . push --no-verify",
            "git commit --no-verify -m x", "git commit -m x --no-veri", "git commit -n -m x",
            "git commit -nm x", "git -C . commit -n -m x", "git -C . commit --no-verify",
            "git config list", "git config list --show-origin", "git -C . config list",
            "git -C . config --list", "git --no-pager config --global --list", "git --no-pager config -l",
            "git credential fill", "git -C . credential fill", "gh auth token",
            "gh auth token --hostname github.com", "az account get-access-token",
            "az account get-access-token --resource x",
            "git push --m origin", "git -C . push --m origin", "git push --mi origin",
            "git push origin ':branches/12-x'", 'git push origin ":refs/heads/x"',
            "git -C . config --global -l", "git --no-pager config --global -l --show-origin",
            "git -C . config list --show-origin", "git --no-pager config list",
            "git -C . config --list --show-origin", "git -C . config -l --show-origin",
            "git push origin -qf", "git push origin -vf", "git -C . push -qf", "git -C . push -vf",
            "git push origin -uf", "git -C . push -uf origin x",
            "git -C . push --mirror", "git -C . push --delete origin x", "git -C . push --prune origin",
            "git -C . push origin :branches/x", "git -C . commit -nm x", "git --no-pager commit -n -m x",
        ]
        for command in commands:
            with self.subTest(command=command):
                # Act
                prompted = self.prompts(command)
                # Assert
                self.assertTrue(prompted)

    def test_askRules_documentedGaps_doNotPrompt(self):
        # Arrange: the gaps that validate-settings.py records next to POLICY_ASK
        commands = [
            "git remote -v", "git -C . config --get remote.origin.url", "git push origin :name",
            "git push -qd origin x", "git push -uvf origin x", "git push --de origin x",
            "git commit -m x -n", "git commit -an -m x",
        ]
        for command in commands:
            with self.subTest(command=command):
                # Act
                prompted = self.prompts(command)
                # Assert
                self.assertFalse(prompted)

    def test_askRules_withdrawnForms_doNotPrompt(self):
        # Arrange: these have no guaranteed prompt; in auto mode they are Claude Code's to judge
        commands = [
            "git log --output=x", "git blame --contents f a.txt", "git config --get --file ~/.pypirc pypi.password",
            "git config -f ~/.x --get k", "git diff --no-index a b", "git diff --ext-diff",
            "git show --textconv HEAD:a.bin",
            "az boards work-item show --id 5 --org https://example.invalid", "az repos pr list",
            "gh pr view 12 -R example.invalid/o/r", "gh pr view https://example.invalid/o/r/pull/1",
            "gh pr view 12 --repo o/r --json x --jq '.a // .b'", "gh repo view example.invalid/o/r",
            "gh pr create --body 'see https://github.com/o/r/pull/1'",
        ]
        for command in commands:
            with self.subTest(command=command):
                # Act
                prompted = self.prompts(command)
                # Assert
                self.assertFalse(prompted)

    def test_askRules_routineCommands_doNotPrompt(self):
        # Arrange
        commands = [
            "git log --oneline", "git -C . log --oneline", "git diff --stat", "git show HEAD",
            "git blame a.txt", "git describe --contains HEAD", "git config --get user.email",
            "gh auth status", "git push origin feature-foo",
            "git push -u origin branches/206-settings-lockdown", "git push origin HEAD:refs/heads/x",
            "git commit -m x", 'git -C /repo commit -m "Opt out" -- CLAUDE.md',
            "git diff --no-ext-diff", "git log -p --no-textconv",
            "git push origin branches/12-full-sync", "git push -u origin branches/7-fuzzy-search",
            "git push -q origin x", "git push -v origin x", "git push --dry-run origin x",
            "git push --porcelain --progress origin x", "git push origin HEAD:branches/12-x",
            "git stash push -m wip", "git commit -am x", "git commit --no-edit", "git commit -F msg.txt",
            "git commit -m 'explain grep -n'", "git log --grep commit -n 5", "git -C . log -n 5",
            "git -C . config --get user.email", "git config listener.port", "git credential-manager --version",
            "git -C . config listener.port", "git -C . commit -m 'document config list'",
            "git -C . log --grep commit -n 5", "git -C . commit --no-edit", "git -C . commit -m 'explain grep -n'",
            "git push origin branches/12-vfs-cache", "git push origin branches/9-qfix",
            "git push origin branches/7-ufo", "git push -qu origin branches/3-qf-x",
            "git log --grep=push --decorate", "git log --grep=push --merges",
            "git commit -m 'push uses --detect false'", "git stash push --message wip",
            "git push --no-thin origin x",
        ]
        for command in commands:
            with self.subTest(command=command):
                # Act
                prompted = self.prompts(command)
                # Assert
                self.assertFalse(prompted)

    def test_askRules_routineAzAndGhReads_doNotPrompt(self):
        # Arrange
        commands = [
            "az account show", "az account list -o table", "az extension list -o table",
            "az --version", "az version",
            "gh pr view 12", "gh pr view 12 -R TimZander/claude",
            "gh pr view 12 --repo TimZander/claude --json body --jq .body",
            "gh pr view 12 --repo=TimZander/claude", "gh pr list --author @me",
            "gh issue list --assignee @me", "gh issue view 7 --comments",
            "gh repo view TimZander/claude", "gh repo view", "gh run list -R TimZander/claude",
            "gh pr checks 12", "gh search issues \"settings lockdown\" --repo TimZander/claude",
        ]
        for command in commands:
            with self.subTest(command=command):
                # Act
                prompted = self.prompts(command)
                # Assert
                self.assertFalse(prompted)


if __name__ == "__main__":
    unittest.main(verbosity=1)
