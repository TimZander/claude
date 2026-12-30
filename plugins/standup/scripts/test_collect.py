#!/usr/bin/env python3
"""Tests for collect.py. They use real git repositories in a temporary folder, and no network. Run:
    python3 plugins/standup/scripts/test_collect.py     (python / py on Windows)
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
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
GITHUB_ORIGIN = "https://github.com/contoso/tools.git"
AZURE_ORIGIN = "https://dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore"


def failed(code: int, stderr: str) -> subprocess.CompletedProcess:
    return subprocess.CompletedProcess(["tool"], code, stdout="", stderr=stderr)


@contextlib.contextmanager
def time_zone(name: str):
    """Run the block in a time zone. Python can't change it on Windows."""
    with mock.patch.dict(os.environ, {"TZ": name}):
        time.tzset()
        yield
    time.tzset()


class WindowTests(unittest.TestCase):
    def test_window_NoDate_StartsOnTheLastWorkday(self):
        # Arrange
        tuesday, wednesday = date(2026, 3, 3), date(2026, 3, 4)
        friday, saturday, sunday, monday = (date(2026, 3, x) for x in (6, 7, 8, 9))
        cases = {wednesday: tuesday, saturday: friday, sunday: friday, monday: friday}
        for today, expected_first in cases.items():
            with self.subTest(today=today):
                # Act
                start, end = collect.window(None, today)
                # Assert
                self.assertEqual((start.date(), end.date()), (expected_first, today))
                self.assertIsNotNone(start.tzinfo)

    def test_window_NamedDay_CoversOnlyThatDay(self):
        # Arrange
        saturday, sunday, later = date(2026, 3, 7), date(2026, 3, 8), date(2026, 3, 20)
        # Act
        start, end = collect.window(saturday, later)
        # Assert
        self.assertEqual((start.date(), end.date()), (saturday, sunday))

    @unittest.skipUnless(hasattr(time, "tzset"), "needs a time zone that Python can change")
    def test_window_DayTheClocksGoForward_Has23Hours(self):
        # Arrange
        clocks_forward = date(2026, 3, 8)
        expected_hours = 23
        with time_zone("America/New_York"):
            # Act
            start, end = collect.window(clocks_forward, clocks_forward)
            # Assert
            self.assertEqual((end - start).total_seconds(), timedelta(hours=expected_hours).total_seconds())


class ParseOriginTests(unittest.TestCase):
    def test_parse_origin_KnownHosts_NamesTheRepository(self):
        # Arrange
        azure = {"host": "azure-devops", "org": "contoso", "project": "Contoso Development", "repo": "ContosoCore"}
        same_name = {**azure, "project": "ContosoCore"}
        github = {"host": "github", "org": "contoso", "project": "", "repo": "tools"}
        cases = {
            AZURE_ORIGIN: azure,
            "https://Dev.Azure.com/contoso/Contoso%20Development/_git/ContosoCore/": azure,
            "https://jo:s3cret@dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore": azure,
            "https://jo%40contoso.com:s3%2Fcret@dev.azure.com/contoso/Contoso%20Development/_git/ContosoCore": azure,
            "https://dev.azure.com/contoso/Contoso%20Development/_git/_optimized/ContosoCore": azure,
            "https://dev.azure.com/contoso/_git/ContosoCore": same_name,
            "https://contoso.visualstudio.com/Contoso%20Development/_git/ContosoCore": azure,
            "https://contoso.visualstudio.com/DefaultCollection/Contoso%20Development/_git/ContosoCore": azure,
            "https://contoso.visualstudio.com/_git/ContosoCore": same_name,
            "git@ssh.dev.azure.com:v3/contoso/Contoso%20Development/ContosoCore": azure,
            "ssh://git@ssh.dev.azure.com/v3/contoso/Contoso%20Development/ContosoCore": azure,
            "contoso@vs-ssh.visualstudio.com:v3/contoso/Contoso%20Development/ContosoCore": azure,
            GITHUB_ORIGIN: github,
            "HTTPS://GitHub.com/contoso/tools/": github,
            "git@github.com:contoso/tools.git": github,
            "git@github.com-work:contoso/tools.git": github,
            "ssh://git@github.com:22/contoso/tools.git": github,
            "ssh://git@ssh.github.com:443/contoso/tools.git": github,
        }
        for url, expected in cases.items():
            with self.subTest(url=url):
                # Act
                origin = collect.parse_origin(url)
                # Assert
                self.assertEqual(origin, expected)

    def test_parse_origin_UnknownHost_ReturnsNothing(self):
        # Arrange
        urls = ("", "https://jo:s3cret@git.example.com/a/b.git", "../local", "https://notgithub.com/a/b")
        for url in urls:
            with self.subTest(url=url):
                # Act
                origin = collect.parse_origin(url)
                # Assert
                self.assertEqual(origin, {})


class RunTests(unittest.TestCase):
    def message(self, **outcome) -> str:
        with mock.patch.object(collect.subprocess, "run", **outcome):
            with self.assertRaises(collect.CommandError) as raised:
                collect.run(["tool"])
        return str(raised.exception)

    def test_run_CommandFails_GivesTheErrorAndNotTheHint(self):
        # Arrange
        exit_code = 128
        cases = {
            "warning: slow\nfatal: detected dubious ownership\nTo add an exception, call:\n\tgit config --global x\n":
                "fatal: detected dubious ownership",
            "\nTo get started with GitHub CLI, please run:  gh auth login\nAlternatively, set GH_TOKEN.\n":
                "To get started with GitHub CLI, please run:  gh auth login",
            "": f"tool exited with {exit_code}",
        }
        for stderr, expected in cases.items():
            with self.subTest(stderr=stderr):
                # Act
                message = self.message(return_value=failed(exit_code, stderr))
                # Assert
                self.assertEqual(message, expected)

    def test_run_MissingOrHangingCommand_SaysSo(self):
        # Arrange
        hang = subprocess.TimeoutExpired("tool", collect.TIMEOUT_SECONDS)
        # Act
        missing_message = self.message(side_effect=FileNotFoundError)
        hanging_message = self.message(side_effect=hang)
        # Assert
        self.assertEqual(missing_message, "tool is not installed")
        self.assertEqual(hanging_message, f"tool gave no answer in {collect.TIMEOUT_SECONDS} s")

    @unittest.skipUnless(os.name == "nt", "only Windows looks for programs in the current folder")
    def test_run_ProgramInTheCurrentFolder_IsNotUsed(self):
        # Arrange
        here = os.getcwd()
        self.addCleanup(os.chdir, here)
        with tempfile.TemporaryDirectory() as folder:
            shutil.copy(Path(os.environ["SystemRoot"]) / "System32" / "whoami.exe", Path(folder) / "planted-tool.exe")
            os.chdir(folder)
            with mock.patch.dict(os.environ):
                os.environ.pop("NoDefaultCurrentDirectoryInExePath", None)
                # Act
                with self.assertRaises(collect.CommandError) as raised:
                    collect.run(["planted-tool"])
            os.chdir(here)
        # Assert
        self.assertEqual(str(raised.exception), "planted-tool is not installed")


class RepositoryTests(unittest.TestCase):
    """Tests with real repositories, side by side in self.root."""

    def setUp(self):
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder, ignore_errors=True)
        self.root = Path(folder).resolve()
        # Keep the developer's own git settings, hooks and environment out of the tests.
        clean = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        clean.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        settings = mock.patch.dict(os.environ, clean, clear=True)
        settings.start()
        self.addCleanup(settings.stop)

    def git(self, folder: Path, *args: str, authored: datetime = NOON, committed: datetime | None = None,
            name: str = ME, email: str = MY_EMAIL) -> None:
        env = {**os.environ, "GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_NAME": name,
               "GIT_COMMITTER_EMAIL": email, "GIT_AUTHOR_DATE": collect.utc(authored),
               "GIT_COMMITTER_DATE": collect.utc(committed or authored)}
        subprocess.run(["git", "-C", str(folder), *args], check=True, capture_output=True, env=env)

    def clone(self, name: str, origin: str = "", identity: bool = True) -> Path:
        folder = self.root / name
        folder.mkdir(parents=True)
        self.git(folder, "init", "-q", "-b", "main")
        if identity:
            self.git(folder, "config", "user.name", ME)
            self.git(folder, "config", "user.email", MY_EMAIL)
        if origin:
            self.git(folder, "remote", "add", "origin", origin)
        return folder

    def commit(self, folder: Path, subject: str, **who) -> None:
        self.git(folder, "commit", "-q", "--allow-empty", "-m", subject, **who)

    def collect(self, *authors: str) -> tuple[dict[str, list[str]], list[tuple[str, str]]]:
        repos, problems = collect.collect_commits(self.root, START, END, set(authors))
        return {x.name: sorted(subject for _, subject in x.commits) for x in repos}, problems

    def main(self, *arguments: str, pulls: list[dict] | None = None) -> str:
        """What main prints, with GitHub answering with pulls."""
        real_run = collect.run

        def run(command: list[str]) -> str:
            return json.dumps(pulls or []) if command[0] == "gh" else real_run(command)

        printed = io.BytesIO()
        with mock.patch.object(collect, "run", run), \
                contextlib.redirect_stdout(io.TextIOWrapper(printed, encoding="ascii")) as stdout:
            code = collect.main(list(arguments))
            stdout.flush()
            text = printed.getvalue().decode("utf-8").replace("\r\n", "\n")
        self.assertEqual(code, 0)
        return text


class CommitTests(RepositoryTests):
    def test_collect_commits_AroundTheWindow_KeepsOnlyTheDay(self):
        # Arrange
        one_second = timedelta(seconds=1)
        repo = self.clone("app")
        self.commit(repo, "before", authored=START - one_second)
        self.commit(repo, "first", authored=START)
        self.commit(repo, "last", authored=END - one_second)
        self.commit(repo, "after", authored=END)
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["first", "last"]}, []))

    def test_collect_commits_OldWorkRebasedInTheWindow_IsLeftOut(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "old", authored=START - timedelta(days=5), committed=NOON)
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": []}, []))

    def test_collect_commits_Authors_MatchByNameOrEmailExactly(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "same name", email="jo@other.example")
        self.commit(repo, "same email", name="JDoe", email=MY_EMAIL.upper())
        self.commit(repo, "teammate", name="Jo Doering", email="doering@contoso.com")
        self.commit(repo, "extra", name="build", email="jdoe@contoso.com")
        # Act
        own, _ = self.collect()
        with_extra, _ = self.collect("jdoe@contoso.com")
        # Assert
        self.assertEqual(own, {"app": ["same email", "same name"]})
        self.assertEqual(with_extra, {"app": ["extra", "same email", "same name"]})

    def test_collect_commits_BranchesMergesNotesAndStashes_OnlyWorkCounts(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "on main")
        self.git(repo, "checkout", "-q", "-b", "side")
        self.commit(repo, "on side")
        self.git(repo, "checkout", "-q", "main")
        self.git(repo, "merge", "-q", "--no-ff", "-m", "a merge", "side")
        self.git(repo, "checkout", "-q", "-b", "other")
        self.commit(repo, "not checked out")
        self.git(repo, "checkout", "-q", "main")
        self.git(repo, "notes", "add", "-m", "a note")
        (repo / "file.txt").write_text("x", encoding="utf-8")
        self.git(repo, "add", "file.txt")
        self.git(repo, "stash")
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["not checked out", "on main", "on side"]}, []))

    def test_collect_commits_OddCharactersInASubject_HideNothing(self):
        # Arrange
        repo = self.clone("app")
        separators = ("\u2028", "\f", "\x1f", "\x85")
        self.commit(repo, "mine")
        for separator in separators:
            self.commit(repo, f"a{separator}b", name="Mate", email="mate@contoso.com")
        self.commit(repo, "also\u2028mine")
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["also\u2028mine", "mine"]}, []))

    def test_collect_commits_NoIdentity_IsAProblemUnlessAnAuthorIsGiven(self):
        # Arrange
        repo = self.clone("app", identity=False)
        self.commit(repo, "work")
        # Act
        without_author = self.collect()
        with_author = self.collect(MY_EMAIL)
        # Assert
        self.assertEqual(without_author, ({"app": []}, [("app", collect.NO_IDENTITY)]))
        self.assertEqual(with_author, ({"app": ["work"]}, []))

    def test_collect_commits_LocalIdentity_WinsOverTheGlobalOne(self):
        # Arrange
        settings = self.root / "global.gitconfig"
        settings.write_text("[user]\n\tname = Someone Else\n\temail = else@contoso.com\n", encoding="utf-8")
        repo = self.clone("app")
        self.commit(repo, "mine")
        self.commit(repo, "not mine", name="Someone Else", email="else@contoso.com")
        # Act
        with mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": str(settings)}):
            result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["mine"]}, []))

    def test_collect_commits_SettingsCannotBeRead_IsAProblem(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "work")
        with (repo / ".git" / "config").open("a", encoding="utf-8") as config:
            config.write("[broken\n")
        # Act
        found, problems = self.collect()
        # Assert
        self.assertEqual(found, {"app": []})
        self.assertEqual([folder for folder, _ in problems], ["app"])
        self.assertIn("bad config", problems[0][1])

    def test_collect_commits_GitDirInTheEnvironment_IsIgnored(self):
        # Arrange
        self.commit(self.clone("app"), "work")
        other = self.clone("other")
        self.commit(other, "other work")
        # Act
        with mock.patch.dict(os.environ, {"GIT_DIR": str(other / ".git")}):
            result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["work"], "other": ["other work"]}, []))

    def test_collect_commits_WorktreesOfOneClone_CountACommitOnceUnderTheClonesName(self):
        # Arrange
        repo = self.clone("tools")
        self.commit(repo, "work")
        self.git(repo, "worktree", "add", "-q", "-b", "side", str(self.root / "tools-side"))
        self.commit(self.root / "tools-side", "side work")
        self.git(repo, "worktree", "add", "-q", "--detach", str(self.root / "a-detached"))
        self.commit(self.root / "a-detached", "detached work")
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"tools": ["detached work", "side work", "work"]}, []))

    def test_collect_commits_TwoClonesOfOneRepository_AreTakenTogether(self):
        # Arrange
        one_day = timedelta(days=1)
        first = self.clone("one", GITHUB_ORIGIN)
        self.commit(first, "in both")
        self.git(first, "tag", "v1")
        self.commit(first, "only in one")
        second = self.clone("two", GITHUB_ORIGIN.replace("contoso", "Contoso"))
        self.commit(second, "in both")
        self.git(second, "tag", "v1")
        self.commit(second, "release", authored=NOON + one_day)
        self.git(second, "tag", "v2")
        # Act
        repos, problems = collect.collect_commits(self.root, START, END, set())
        # Assert
        self.assertEqual([x.name for x in repos], ["tools"])
        self.assertEqual(sorted(subject for _, subject in repos[0].commits), ["in both", "only in one"])
        self.assertEqual(repos[0].tag[1], "v2")
        self.assertEqual(problems, [])

    def test_collect_commits_SameNameInTwoProjects_StaysApart(self):
        # Arrange
        self.commit(self.clone("one", AZURE_ORIGIN), "first")
        self.commit(self.clone("two", AZURE_ORIGIN.replace("Development", "Archive")), "second")
        expected_repositories = 2
        # Act
        repos, _ = collect.collect_commits(self.root, START, END, set())
        # Assert
        self.assertEqual(len(repos), expected_repositories)

    def test_collect_commits_RebasedCopyOnAnotherBranch_IsCountedOnce(self):
        # Arrange
        one_hour = timedelta(hours=1)
        repo = self.clone("app")
        self.commit(repo, "base", authored=START - one_hour)
        self.git(repo, "checkout", "-q", "-b", "before")
        self.commit(repo, "work")
        self.git(repo, "checkout", "-q", "-b", "after", "main")
        self.commit(repo, "work", committed=NOON + one_hour)
        # Act
        result = self.collect()
        # Assert
        self.assertEqual(result, ({"app": ["work"]}, []))

    def test_collect_commits_DamagedGitFolders_AreReportedAndTheRestRead(self):
        # Arrange
        self.commit(self.clone("app"), "work")
        self.clone("empty")
        (self.root / "no-repository").mkdir()
        (self.root / "gone").mkdir()
        (self.root / "gone" / ".git").write_text("gitdir: /no/such/place\n", encoding="utf-8")
        (self.root / "hollow" / ".git").mkdir(parents=True)
        # Act
        found, problems = self.collect()
        # Assert
        self.assertEqual(found, {"app": ["work"], "empty": []})
        self.assertEqual([folder for folder, _ in problems], ["gone", "hollow"])
        self.assertTrue(all("damaged" in problem for _, problem in problems), problems)

    def test_find_clones_UnreadableFolder_IsAProblem(self):
        # Arrange
        self.clone("app")
        (self.root / "locked").mkdir()
        real_stat = Path.stat

        def stat(path: Path, **options):
            if path.parent.name == "locked":
                raise PermissionError("access denied")
            return real_stat(path, **options)

        # Act
        with mock.patch.object(Path, "stat", stat):
            folders, problems = collect.find_clones(self.root)
        # Assert
        self.assertEqual([x.name for x in folders], ["app"])
        self.assertEqual(problems, [("locked", "access denied")])


class DefaultRootTests(RepositoryTests):
    def test_default_root_CloneAndSubfolder_IsTheClonesParent(self):
        # Arrange
        source = self.clone("app") / "src"
        source.mkdir()
        for here in (source, source.parent):
            with self.subTest(here=here):
                # Act
                root = collect.default_root(here)
                # Assert
                self.assertEqual(root, self.root)

    def test_default_root_NestedWorktree_IsTheMainClonesParent(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "work")
        nested = repo / ".claude" / "worktrees" / "side"
        self.git(repo, "worktree", "add", "-q", "-b", "side", str(nested))
        # Act
        root = collect.default_root(nested)
        # Assert
        self.assertEqual(root, self.root)

    def test_default_root_WorktreeOfABareRepository_IsTheFolderThatHoldsIt(self):
        # Arrange
        repo = self.clone("app")
        self.commit(repo, "work")
        self.git(self.root, "clone", "-q", "--bare", str(repo), "app.git")
        self.git(self.root / "app.git", "worktree", "add", "-q", "-b", "side", str(self.root / "app-side"))
        # Act
        root = collect.default_root(self.root / "app-side")
        # Assert
        self.assertEqual(root, self.root)

    def test_default_root_Submodule_IsTheParentOfTheOuterClone(self):
        # Arrange
        library = self.clone("library")
        self.commit(library, "work")
        app = self.clone("app")
        self.git(app, "-c", "protocol.file.allow=always", "submodule", "add", "-q", str(library), "lib")
        # Act
        root = collect.default_root(app / "lib")
        # Assert
        self.assertEqual(root, self.root)

    def test_default_root_OutsideARepository_IsTheCurrentFolder(self):
        # Arrange
        here = self.root / "plain"
        here.mkdir()
        # Act
        root = collect.default_root(here)
        # Assert
        self.assertEqual(root, here)


class GithubTests(unittest.TestCase):
    def pull(self, number: int, state: str = "open", created: datetime = NOON, closed: datetime | None = None,
             repo: str = "contoso/tools", draft: bool = False, title: str = "A change") -> dict:
        return {"number": number, "title": title, "state": state, "isDraft": draft,
                "createdAt": collect.utc(created), "closedAt": collect.utc(closed) if closed else "0001-01-01T00:00:00Z",
                "repository": {"nameWithOwner": repo}}

    def collect(self, *pulls: dict) -> tuple[list[str], list[str], list[str]]:
        with mock.patch.object(collect, "run", return_value=json.dumps(pulls)):
            return collect.collect_github(START, END, {"tools"})

    def test_collect_github_Events_AreThoseInsideTheWindow(self):
        # Arrange
        one_second = timedelta(seconds=1)
        before, last = START - one_second, END - one_second
        draft, same_day, merged_at_start, merged_at_end, closed, neither, opened_at_start = range(1, 8)
        pulls = [
            self.pull(opened_at_start, created=START),
            self.pull(draft, draft=True),
            self.pull(same_day, "merged", closed=last),
            self.pull(merged_at_start, "merged", before, START),
            self.pull(merged_at_end, "merged", last, END),
            self.pull(closed, "closed", closed=NOON, draft=True),
            self.pull(neither, "merged", before, END),
        ]
        # Act
        here, elsewhere, problems = self.collect(*pulls)
        # Assert
        self.assertEqual(here, [
            f"contoso/tools#{draft} [opened in window; now draft] A change",
            f"contoso/tools#{same_day} [opened and merged in window; now merged] A change",
            f"contoso/tools#{merged_at_start} [merged in window; now merged] A change",
            f"contoso/tools#{merged_at_end} [opened in window; now merged] A change",
            f"contoso/tools#{closed} [opened and closed in window; now closed] A change",
            f"contoso/tools#{opened_at_start} [opened in window; now open] A change",
        ])
        self.assertEqual((elsewhere, problems), ([], []))

    def test_collect_github_Repositories_CountAsClonedByNameWhoeverOwnsThem(self):
        # Arrange
        own, original, personal = 1, 2, 3
        pulls = [self.pull(own, repo="jo/tools"), self.pull(original, repo="Contoso/Tools"),
                 self.pull(personal, repo="jo/recipes")]
        # Act
        here, elsewhere, _ = self.collect(*pulls)
        # Assert
        self.assertEqual([x.split(" ")[0] for x in here], [f"Contoso/Tools#{original}", f"jo/tools#{own}"])
        self.assertEqual([x.split(" ")[0] for x in elsewhere], [f"jo/recipes#{personal}"])

    def test_collect_github_Search_AsksForOwnPullRequestsSinceTheStartOldestFirst(self):
        # Arrange
        expected = ["gh", "search", "prs", "--author", "@me", "--updated", f">={collect.utc(START)}", "--sort", "updated",
                    "--order", "asc", "--limit", str(collect.GITHUB_LIMIT), "--json",
                    "number,title,state,isDraft,createdAt,closedAt,repository"]
        # Act
        with mock.patch.object(collect, "run", return_value="[]") as run:
            collect.collect_github(START, END, set())
        # Assert
        run.assert_called_once_with(expected)

    def test_collect_github_FullPage_SaysThatThereMayBeMore(self):
        # Arrange
        limit = 2
        pulls = [self.pull(number) for number in range(limit)]
        # Act
        with mock.patch.object(collect, "GITHUB_LIMIT", limit):
            _, _, full = self.collect(*pulls)
            _, _, not_full = self.collect(*pulls[1:])
        # Assert
        self.assertEqual(full, [f"GitHub pull requests: only the first {limit} were read; there may be more"])
        self.assertEqual(not_full, [])

    def test_collect_github_GhFailsOrAnswersNonsense_IsAProblemNotAFailure(self):
        # Arrange
        answers = ({"side_effect": collect.CommandError("gh is not installed")}, {"return_value": "<html>"})
        for answer in answers:
            with self.subTest(answer=answer), mock.patch.object(collect, "run", **answer):
                # Act
                here, elsewhere, problems = collect.collect_github(START, END, set())
                # Assert
                self.assertEqual((here, elsewhere), ([], []))
                self.assertRegex(problems[0], r"^GitHub pull requests: .+")


class MainTests(RepositoryTests):
    def pull(self, number: int, repo: str) -> dict:
        return {"number": number, "title": "A change", "state": "open", "isDraft": False,
                "createdAt": collect.utc(NOON), "closedAt": "", "repository": {"nameWithOwner": repo}}

    def test_main_EverySection_IsPrinted(self):
        # Arrange
        one_hour = timedelta(hours=1)
        known, unread, personal = 1, 2, 3
        long_subject = "x" * (collect.TEXT_WIDTH + 1)
        core = self.clone("core", AZURE_ORIGIN)
        self.commit(core, long_subject, authored=NOON - one_hour)
        self.commit(core, "Größe → fixed\x1b[31m", authored=NOON)
        self.git(core, "tag", "v1")
        self.clone("quiet", "https://dev.azure.com/contoso/Contoso%20Archive/_git/Quiet")
        self.clone("tools", GITHUB_ORIGIN)
        (self.root / "gone").mkdir()
        (self.root / "gone" / ".git").write_text("gitdir: /no/such/place\n", encoding="utf-8")
        pulls = [self.pull(known, "contoso/tools"), self.pull(unread, "contoso/gone"), self.pull(personal, "jo/recipes")]
        # Act
        text = self.main("--date", DAY.isoformat(), "--root", str(self.root), pulls=pulls)
        # Assert
        without_hashes = "\n".join(x[9:] if x[8:12] == " Wed" else x for x in text.splitlines())
        self.assertEqual(without_hashes, "\n".join([
            "WINDOW Wednesday 2026-03-04 (local)",
            f"UTC {collect.utc(START)} to {collect.utc(END)} (end not included)",
            f"FOLDER {self.root} (3 repositories)",
            "",
            "AZURE DEVOPS PROJECTS",
            "contoso / Contoso Archive",
            "contoso / Contoso Development",
            "",
            "COMMITS 2",
            "== ContosoCore | newest local tag v1 (2026-03-04)",
            f"Wed 11:00 {long_subject[:-1]}",
            "Wed 12:00 Größe → fixed [31m",
            "",
            "GITHUB PULL REQUESTS 2",
            f"contoso/gone#{unread} [opened in window; now open] A change",
            f"contoso/tools#{known} [opened in window; now open] A change",
            "",
            "GITHUB PULL REQUESTS IN REPOSITORIES NOT CLONED HERE 1",
            f"jo/recipes#{personal} [opened in window; now open] A change",
            "",
            "PROBLEMS",
            "gone: its .git is damaged, or points to a folder that doesn't exist",
        ]))

    def test_main_NoDate_CoversEverythingSinceTheLastWorkday(self):
        # Arrange
        monday = date(2026, 3, 9)
        saturday_noon = collect.window(date(2026, 3, 7), monday)[0] + timedelta(hours=12)
        repo = self.clone("app")
        self.commit(repo, "weekend work", authored=saturday_noon)
        # Act
        with mock.patch.object(collect, "date", wraps=date) as today:
            today.today.return_value = monday
            text = self.main("--root", str(self.root), "--no-github")
        # Assert
        self.assertIn("WINDOW Friday 2026-03-06 to Sunday 2026-03-08 (local)", text)
        self.assertIn("Sat 12:00 weekend work", text)

    def test_main_HomeFolderAndMixedCaseAuthors_AreUnderstood(self):
        # Arrange
        repo = self.clone("app", identity=False)
        self.commit(repo, "by email", name="build", email="jdoe@contoso.com")
        self.commit(repo, "by name", name="j. doe", email="other@contoso.com")
        home = {"HOME": str(self.root.parent), "USERPROFILE": str(self.root.parent)}
        # Act
        with mock.patch.dict(os.environ, home):
            text = self.main("--date", DAY.isoformat(), "--root", f"~/{self.root.name}", "--author", "JDoe@Contoso.com",
                             "--author", "J. Doe", "--no-github")
        # Assert
        self.assertIn("COMMITS 2", text)

    def test_main_NoRoot_UsesTheClonesNextToTheCurrentOne(self):
        # Arrange
        here = self.clone("here")
        self.commit(self.clone("app"), "work")
        # Act
        with mock.patch.object(collect.Path, "cwd", return_value=here):
            text = self.main("--date", DAY.isoformat(), "--no-github")
        # Assert
        self.assertIn("== app", text)

    def test_main_NoRepositories_SaysSoAndTheSameProblemIsPrintedOnce(self):
        # Arrange
        empty = self.root / "empty"
        empty.mkdir()
        for name in ("one", "two"):
            self.clone(name, identity=False)
        # Act
        without_repositories = self.main("--root", str(empty), "--no-github")
        without_identity = self.main("--root", str(self.root), "--no-github")
        # Assert
        self.assertIn(f"PROBLEMS\nno git repositories could be read directly under {empty}", without_repositories)
        self.assertIn(f"PROBLEMS\none, two: {collect.NO_IDENTITY}", without_identity)

    @unittest.skipUnless(hasattr(time, "tzset"), "needs a time zone that Python can change")
    def test_main_AnyTimeZone_ShowsLocalTimes(self):
        # Arrange
        repo = self.clone("app")
        for name in ("Pacific/Auckland", "America/Denver", "UTC"):
            with self.subTest(zone=name), time_zone(name):
                noon = collect.window(DAY, DAY)[0] + timedelta(hours=12)
                self.commit(repo, f"in {name}", authored=noon)
                self.git(repo, "tag", "-f", "v1")
                # Act
                text = self.main("--date", DAY.isoformat(), "--root", str(self.root), "--no-github")
                # Assert
                self.assertIn(f"Wed 12:00 in {name}", text)

    def test_main_BadArguments_ExitWithTwoAndSayWhy(self):
        # Arrange
        usage_error = 2
        broken = self.root / "broken"
        broken.mkdir()
        (broken / ".git").write_text("gitdir: /no/such/place\n", encoding="utf-8")
        tomorrow = (date.today() + timedelta(days=1)).isoformat()
        cases = {
            ("--date", "yesterday"): "not a date like",
            ("--date", tomorrow): "in the future",
            ("--date", "9999-12-31"): "in the future",
            ("--date", "1960-01-01"): "before 2005",
            ("--root", str(self.root / "missing")): "name their folder with --root",
            ("--no-github",): "name their folder with --root",
        }
        for arguments, reason in cases.items():
            with self.subTest(arguments=arguments), contextlib.redirect_stderr(io.StringIO()) as stderr, \
                    mock.patch.object(collect.Path, "cwd", return_value=broken):
                # Act
                with self.assertRaises(SystemExit) as stopped:
                    collect.main(list(arguments))
                # Assert
                self.assertEqual(stopped.exception.code, usage_error)
                self.assertIn(reason, stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
