#!/usr/bin/env python3
"""Check that the skill's frontmatter keeps Checkmarx's write tools out of reach."""
from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

PLUGIN = Path(__file__).resolve().parents[1]
REPO = PLUGIN.parents[1]
sys.path.insert(0, str(REPO / "scripts"))
grants = __import__("check-allowed-tools").tool_grants

SKILL = (PLUGIN / "skills/checkmarx-triage/SKILL.md").read_text(encoding="utf-8")
README = (PLUGIN / "README.md").read_text(encoding="utf-8")
WRITE_TOOLS = {"triggerScan", "createProject", "createApplication", "associateProject",
               "changeFindingState", "changeFindingSeverity"}


def hook_matcher() -> str:
    return re.search(r'^    - matcher: "(.+)"$', SKILL, re.MULTILINE).group(1)


class ToolRestrictionTests(unittest.TestCase):
    def test_disallowed_tools_lists_every_write_tool(self):
        self.assertEqual({f"mcp__checkmarx__{x}" for x in WRITE_TOOLS}, set(grants(SKILL, "disallowed-tools")))

    def test_allowed_tools_grants_no_write_tool_or_wildcard(self):
        for entry in grants(SKILL):
            self.assertNotIn(entry.rsplit("__", 1)[-1], WRITE_TOOLS)
            self.assertRegex(entry, r"^mcp__(checkmarx|azure-devops)__[A-Za-z_]+$")
            self.assertNotIn("write", entry)

    def test_hook_blocks_write_tools_under_any_server_name(self):
        for server in ("checkmarx", "plugin_other_cx"):
            for tool in WRITE_TOOLS:
                self.assertRegex(f"mcp__{server}__{tool}", f"^(?:{hook_matcher()})$")
        self.assertIn('command: "exit 2"', SKILL)

    def test_hook_does_not_match_the_granted_read_tools(self):
        for entry in grants(SKILL):
            self.assertIsNone(re.search(hook_matcher(), entry), entry)

    def test_readme_deny_example_lists_every_write_tool(self):
        block = json.loads(re.search(r"```json\n(.+?)```", README, re.DOTALL).group(1))
        self.assertEqual({f"mcp__checkmarx__{x}" for x in WRITE_TOOLS}, set(block["permissions"]["deny"]))


if __name__ == "__main__":
    unittest.main()
