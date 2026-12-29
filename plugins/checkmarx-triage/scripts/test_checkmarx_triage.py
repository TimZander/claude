#!/usr/bin/env python3
"""Check that the skill's frontmatter keeps Checkmarx's write tools out of reach. Run:
    python3 plugins/checkmarx-triage/scripts/test_checkmarx_triage.py     (python / py on Windows)
"""
from __future__ import annotations

import importlib.util
import json
import re
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location("check_allowed_tools", PLUGIN.parents[1] / "scripts" / "check-allowed-tools.py")
checker = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checker)

SKILL = (PLUGIN / "skills" / "checkmarx-triage" / "SKILL.md").read_text(encoding="utf-8")
README = (PLUGIN / "README.md").read_text(encoding="utf-8")
_, FRONTMATTER, BODY = SKILL.split("---\n", 2)

WRITE_TOOLS = ["triggerScan", "createProject", "createApplication", "associateProject", "changeFindingState", "changeFindingSeverity"]
READ_TOOLS = {
    "mcp__checkmarx__resolveProject", "mcp__checkmarx__listProjects", "mcp__checkmarx__getProjectConfig",
    "mcp__checkmarx__listScans", "mcp__checkmarx__getScanDetails", "mcp__checkmarx__listFindings",
    "mcp__checkmarx__getFindingDetails", "mcp__azure-devops__repo_pull_request", "mcp__azure-devops__repo_pull_request_thread",
}
MATCHER = f"mcp__.*__({'|'.join(WRITE_TOOLS)})$"
# The whole block, compared as text: another event, key, type, exit code or nesting would leave the tools unblocked.
# The command prints no reason because PowerShell, which runs hooks where there is no Git Bash, can't parse `>&2`:
# it would exit with 1, which blocks nothing.
HOOKS = f"""hooks:
  PreToolUse:
    - matcher: "{MATCHER}"
      hooks:
        - type: command
          command: "exit 2"
"""


class SkillFrontmatterTests(unittest.TestCase):
    def test_disallowedTools_asShipped_listsEveryWriteTool(self):
        # Arrange
        expected = {f"mcp__checkmarx__{x}" for x in WRITE_TOOLS}
        # Act
        actual = set(checker.tool_grants(SKILL, "disallowed-tools"))
        # Assert
        self.assertEqual(expected, actual)

    def test_allowedTools_asShipped_isExactlyTheReadTools(self):
        # Arrange
        expected = sorted(READ_TOOLS)
        # Act
        actual = sorted(checker.tool_grants(SKILL))
        # Assert
        self.assertEqual(expected, actual)

    def test_hooks_asShipped_isExactlyTheBlockingHook(self):
        # Arrange
        start = FRONTMATTER.index("hooks:\n")
        # Act
        actual = FRONTMATTER[start:]
        # Assert
        self.assertEqual(HOOKS, actual)


class HookMatcherTests(unittest.TestCase):
    """Claude Code searches for the pattern anywhere in the tool's name, so these tests do too."""

    def test_matcher_writeToolOnAnyServer_matches(self):
        # Arrange
        names = [f"mcp__{server}__{x}" for server in ("checkmarx", "plugin_other_cx") for x in WRITE_TOOLS]
        # Act
        missed = [x for x in names if re.search(MATCHER, x) is None]
        # Assert
        self.assertEqual([], missed)

    def test_matcher_readToolOrLongerName_doesNotMatch(self):
        # Arrange
        names = [*READ_TOOLS, "mcp__tracker__createProjectItem", "mcp__tracker__changeFindingStateLabel"]
        # Act
        matched = [x for x in names if re.search(MATCHER, x)]
        # Assert
        self.assertEqual([], matched)


class ReadmeTests(unittest.TestCase):
    def test_denyExample_asShipped_listsEveryWriteTool(self):
        # Arrange
        expected = {f"mcp__checkmarx__{x}" for x in WRITE_TOOLS}
        blocks = re.findall(r"```json\n(.+?)```", README, re.DOTALL)
        # Act
        denied = [json.loads(x)["permissions"]["deny"] for x in blocks if '"deny"' in x]
        # Assert
        self.assertEqual([expected], [set(x) for x in denied])

    def test_setupCommands_inReadmeAndSkill_areTheSame(self):
        # Arrange
        pattern = r"^ *(claude mcp .+)$"
        # Act
        in_readme, in_skill = (re.findall(pattern, x, re.MULTILINE) for x in (README, BODY))
        # Assert
        self.assertEqual(2, len(in_readme))
        self.assertEqual(in_readme, in_skill)


if __name__ == "__main__":
    unittest.main()
