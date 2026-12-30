#!/usr/bin/env python3
"""Tests for collect.py. They use real git repositories in a temporary folder, and no network. Run:
    python3 plugins/standup/scripts/test_collect.py     (python / py on Windows)
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import collect

DAY = date(2026, 3, 4)  # a Wednesday
START, END = collect.window(DAY, DAY)
NOON = START + timedelta(hours=12)
ME, MY_EMAIL = "Jo Doe", "jo@contoso.com"


class WindowTests(unittest.TestCase):
    def days(self, day: date | None, today: date) -> tuple[date, date]:
        start, end = collect.window(day, today)
        self.assertIsNotNone(start.tzinfo)
        return start.date(), end.date()

    def test_window_MidWeek_CoversYesterday(self):
        self.assertEqual(self.days(None, date(2026, 3, 4)), (date(2026, 3, 3), date(2026, 3, 4)))

    def test_window_Monday_CoversFridayAndTheWeekend(self):
        self.assertEqual(self.days(None, date(2026, 3, 9)), (date(2026, 3, 6), date(2026, 3, 9)))

    def test_window_Sunday_CoversFridayAndSaturday(self):
        self.assertEqual(self.days(None, date(2026, 3, 8)), (date(2026, 3, 6), date(2026, 3, 8)))

    def test_window_NamedDay_CoversOnlyThatDay(self):
        self.assertEqual(self.days(date(2026, 3, 7), date(2026, 3, 20)), (date(2026, 3, 7), date(2026, 3, 8)))


class ParseOriginTests(unittest.TestCase):
    def test_parse_origin_KnownHosts_NamesTheRepository(self):
        azure = {"host": "azure-devops", "org": "contoso", "project": "Contoso Development", "repo": "ContosoCore"}
        github = {"host": "github", "org": "contoso", "project": "", "repo": "tools"}
        cases = {
            "https://dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore": azure,
            "https://jo:s3cret@dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore": azure,
            "https://contoso.visualstudio.com/Contoso%20Development/_git/ContosoCore": azure,
            "https://contoso.visualstudio.com/DefaultCollection/Contoso%20Development/_git/ContosoCore": azure,
            "git@ssh.dev.azure.com:v3/contoso/Contoso%20Development/ContosoCore": azure,
            "https://github.com/contoso/tools.git": github,
            "https://github.com/contoso/tools/": github,
            "git@github.com:contoso/tools.git": github,
        }
        for url, expected in cases.items():
            with self.subTest(url=url):
                self.assertEqual(collect.parse_origin(url), expected)

    def test_parse_origin_UnknownHost_ReturnsNothing(self):
        for url in ("", "https://git.example.com/a/b.git", "../local"):
            self.assertEqual(collect.parse_origin(url), {})


class CommitTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(ignore_cleanup_errors=True) if sys.version_info >= (3, 10) \
            else tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        # Keep the developer's own git settings and hooks out of the tests.
        settings = mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
        settings.start()
        self.addCleanup(settings.stop)

    def git(self, folder: Path, *args: str, authored: datetime = NOON, committed: datetime | None = None,
            name: str = ME, email: str = MY_EMAIL) -> None:
        env = {**os.environ, "GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_NAME": name,
               "GIT_COMMITTER_EMAIL": email, "GIT_AUTHOR_DATE": collect.utc(authored),
               "GIT_COMMITTER_DATE": collect.utc(committed or authored)}
        subprocess.run(["git", "-C", str(folder), *args], check=True, capture_output=True, env=env)

    def clone(self, name: str, origin: str = "") -> Path:
        folder = self.root / name
        folder.mkdir()
        self.git(folder, "init", "-q")
        self.git(folder, "config", "user.name", ME)
        self.git(folder, "config", "user.email", MY_EMAIL)
        if origin:
            self.git(folder, "remote", "add", "origin", origin)
        return folder

    def commit(self, folder: Path, subject: str, **who) -> None:
        self.git(folder, "commit", "-q", "--allow-empty", "-m", subject, **who)

    def collect(self, *authors: str) -> tuple[dict[str, list[str]], list[str]]:
        repos, problems = collect.collect_commits(self.root, START, END, set(authors))
        return {x["name"]: sorted(subject for _, subject in x["commits"].values()) for x in repos}, problems

    def test_collect_commits_AroundTheWindow_KeepsOnlyTheDay(self):
        repo = self.clone("app")
        self.commit(repo, "before", authored=START - timedelta(seconds=1))
        self.commit(repo, "first", authored=START)
        self.commit(repo, "last", authored=END - timedelta(seconds=1))
        self.commit(repo, "after", authored=END)
        self.assertEqual(self.collect(), ({"app": ["first", "last"]}, []))

    def test_collect_commits_OldWorkRebasedInTheWindow_IsLeftOut(self):
        repo = self.clone("app")
        self.commit(repo, "old", authored=START - timedelta(days=5), committed=NOON)
        self.assertEqual(self.collect(), ({"app": []}, []))

    def test_collect_commits_Authors_MatchByNameOrEmailExactly(self):
        repo = self.clone("app")
        self.commit(repo, "same name", email="jo@other.example")
        self.commit(repo, "same email", name="JDoe", email=MY_EMAIL.upper())
        self.commit(repo, "teammate", name="Jo Doering", email="doering@contoso.com")
        self.commit(repo, "extra", name="build", email="jdoe@contoso.com")
        self.assertEqual(self.collect()[0], {"app": ["same email", "same name"]})
        self.assertEqual(self.collect("jdoe@contoso.com")[0], {"app": ["extra", "same email", "same name"]})

    def test_collect_commits_WorktreesClonesAndStashes_CountACommitOnce(self):
        origin = "https://github.com/contoso/tools.git"
        repo = self.clone("tools", origin)
        self.commit(repo, "work")
        self.git(repo, "worktree", "add", "-q", "-b", "side", str(self.root / "tools-side"))
        self.commit(self.root / "tools-side", "side work")
        self.git(self.root, "clone", "-q", str(repo), "tools-copy")
        self.git(self.root / "tools-copy", "config", "user.name", ME)
        self.git(self.root / "tools-copy", "remote", "set-url", "origin", origin)
        (repo / "file.txt").write_text("x", encoding="utf-8")
        self.git(repo, "add", "file.txt")
        self.git(repo, "stash")
        self.assertEqual(self.collect(), ({"tools": ["side work", "work"]}, []))

    def test_collect_commits_BrokenWorktree_IsReportedAndTheRestRead(self):
        self.commit(self.clone("app"), "work")
        (self.root / "gone").mkdir()
        (self.root / "gone" / ".git").write_text("gitdir: /no/such/place\n", encoding="utf-8")
        found, problems = self.collect()
        self.assertEqual(found, {"app": ["work"]})
        self.assertEqual(len(problems), 1)
        self.assertTrue(problems[0].startswith("gone: "), problems)

    def test_collect_commits_NoRepositories_SaysSo(self):
        self.assertIn("no git repositories", self.collect()[1][0])

    def test_default_root_InASubfolderOfAWorktree_IsTheMainClonesParent(self):
        repo = self.clone("app")
        self.commit(repo, "work")
        nested = repo / ".claude" / "worktrees" / "side"
        self.git(repo, "worktree", "add", "-q", "-b", "side", str(nested))
        (nested / "src").mkdir()
        with mock.patch.object(collect.Path, "cwd", return_value=nested / "src"):
            self.assertEqual(collect.default_root(), self.root)

    def test_main_WithCommits_PrintsWindowProjectAndTag(self):
        repo = self.clone("core", "https://dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore")
        self.commit(repo, "Größe → fixed")
        self.git(repo, "tag", "v1")
        done = subprocess.run([sys.executable, str(Path(collect.__file__)), "--date", DAY.isoformat(), "--root",
                               str(self.root), "--no-github"], capture_output=True, check=True)
        text = done.stdout.decode("utf-8")
        for expected in ("WINDOW Wednesday 2026-03-04 (local)", "contoso / Contoso Development", "COMMITS 1",
                         "== ContosoCore | newest local tag v1 (2026-03-04)", "12:00 Größe → fixed"):
            self.assertIn(expected, text)
        self.assertNotIn("PROBLEMS", text)


class GithubTests(unittest.TestCase):
    def pull(self, number: int, state: str = "open", created: datetime = NOON, closed: datetime | None = None,
             repo: str = "contoso/tools", draft: bool = False) -> dict:
        return {"number": number, "title": f"PR {number}", "state": state, "isDraft": draft,
                "createdAt": collect.utc(created), "closedAt": collect.utc(closed) if closed else "0001-01-01T00:00:00Z",
                "repository": {"nameWithOwner": repo}}

    def collect(self, *pulls: dict) -> tuple[list[str], list[str], list[str]]:
        with mock.patch.object(collect, "run", return_value=json.dumps(pulls)):
            return collect.collect_github(START, END, {"contoso/tools"})

    def test_collect_github_Events_AreThoseInsideTheWindow(self):
        before, after = START - timedelta(hours=1), END + timedelta(hours=1)
        here, elsewhere, problems = self.collect(
            self.pull(1, draft=True), self.pull(2, "merged", closed=NOON), self.pull(3, "merged", before, NOON),
            self.pull(4, "merged", NOON, after), self.pull(5, "closed", NOON, NOON), self.pull(6, "merged", before, after))
        self.assertEqual(here, [
            "contoso/tools#1 [opened in window; now draft] PR 1",
            "contoso/tools#2 [opened and merged in window; now merged] PR 2",
            "contoso/tools#3 [merged in window; now merged] PR 3",
            "contoso/tools#4 [opened in window; now merged] PR 4",
            "contoso/tools#5 [opened and closed in window; now closed] PR 5",
        ])
        self.assertEqual((elsewhere, problems), ([], []))

    def test_collect_github_RepositoryWithoutAClone_IsListedApart(self):
        here, elsewhere, _ = self.collect(self.pull(1, repo="Contoso/Tools"), self.pull(2, repo="jo/recipes"))
        self.assertEqual((len(here), len(elsewhere)), (1, 1))
        self.assertIn("jo/recipes#2", elsewhere[0])

    def test_collect_github_GhMissing_IsAProblemNotAFailure(self):
        with mock.patch.object(collect.subprocess, "run", side_effect=FileNotFoundError):
            here, elsewhere, problems = collect.collect_github(START, END, set())
        self.assertEqual((here, elsewhere, problems), ([], [], ["GitHub pull requests: gh is not installed"]))


class UsageTests(unittest.TestCase):
    def test_main_BadArguments_ExitWithTwo(self):
        for arguments in (["--date", "yesterday"], ["--root", "/no/such/folder"]):
            with self.subTest(arguments=arguments), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as stopped:
                    collect.main(arguments)
                self.assertEqual(stopped.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
