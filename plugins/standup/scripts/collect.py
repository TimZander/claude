#!/usr/bin/env python3
"""Print what one person did in a time window: commits in every local clone, and GitHub pull requests.

    python collect.py [--date YYYY-MM-DD] [--root DIR] [--author NAME_OR_EMAIL]... [--no-github]

Without --date, the window runs from the start of the last workday (Monday to Friday) to the start of
today, so on a Monday it covers Friday and the weekend. With --date it is that one day. Local time.
--no-github is for a machine without `gh`, where the search would only add a problem to the report.

Read-only: it runs `git log` and similar, and `gh search prs`. It never fetches. Python 3.9+, no packages.
Exits 0 with a PROBLEMS section when only part of the data could be read, and 2 on a usage error.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path

GITHUB_LIMIT = 200
TEXT_WIDTH = 160
TIMEOUT_SECONDS = 60
EARLIEST_DATE = date(2005, 1, 1)  # git is from 2005, and Windows can't convert very old dates to local time
NO_IDENTITY = "no git user.name or user.email is set, so your commits can't be told apart; set one or pass --author"


class CommandError(RuntimeError):
    """A command that didn't work. The message is one line; code is its exit code, if it ran to the end."""

    def __init__(self, message: str, code: int | None = None):
        super().__init__(message)
        self.code = code


@dataclass
class Clone:
    """One clone, or several of the same repository taken together."""

    name: str
    origin: dict[str, str]
    # By author time and subject, not by hash: a rebased or cherry-picked copy keeps both.
    commits: dict[tuple[int, str], str] = field(default_factory=dict)
    tag: tuple[int, str] = (0, "")


def window(day: date | None, today: date) -> tuple[datetime, datetime]:
    """The start and end of the window, as aware local times. The end is exclusive."""
    if day is not None:
        first, last = day, day + timedelta(days=1)
    else:
        first, last = today - timedelta(days=1), today
        while first.weekday() > 4:
            first -= timedelta(days=1)
    return datetime.combine(first, time()).astimezone(), datetime.combine(last, time()).astimezone()


def utc(moment: datetime) -> str:
    return moment.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def local(seconds: int) -> datetime:
    return datetime.fromtimestamp(seconds, timezone.utc).astimezone()


def error_line(stderr: str) -> str:
    """The line that says what went wrong. The last one is often only a hint."""
    lines = [x.strip() for x in stderr.splitlines() if x.strip()]
    return next((x for x in lines if x.startswith(("fatal:", "error:"))), lines[0] if lines else "")


def run(command: list[str]) -> str:
    """The command's output. Raises CommandError."""
    # Without this, Windows looks for git and gh in the current folder before PATH. It has to be set in
    # this process, not only for the command.
    os.environ["NoDefaultCurrentDirectoryInExePath"] = "1"
    # GIT_DIR and the like, set inside a git hook, would point every clone at one repository.
    redirects = ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_NAMESPACE")
    env = {key: value for key, value in os.environ.items() if key not in redirects}
    env.update(GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0")
    try:
        done = subprocess.run(command, capture_output=True, text=True, encoding="utf-8", errors="replace",
                              stdin=subprocess.DEVNULL, timeout=TIMEOUT_SECONDS, env=env)
    except FileNotFoundError:
        raise CommandError(f"{command[0]} is not installed") from None
    except subprocess.TimeoutExpired:
        raise CommandError(f"{command[0]} gave no answer in {TIMEOUT_SECONDS} s") from None
    if done.returncode != 0:
        raise CommandError(error_line(done.stderr) or f"{command[0]} exited with {done.returncode}", done.returncode)
    return done.stdout


def git(folder: Path, *args: str) -> str:
    return run(["git", "-C", str(folder), *args])


def identity_and_origin(folder: Path) -> dict[str, str]:
    """The git settings that apply in a clone, in one call, since starting git is slow on Windows."""
    try:
        listed = git(folder, "config", "-z", "--get-regexp", r"^(user\.(name|email)|remote\.origin\.url)$")
    except CommandError as error:
        if error.code == 1:  # none of them is set
            return {}
        raise
    pairs = (entry.partition("\n") for entry in listed.split("\0") if entry)
    return {key: value for key, _, value in pairs}  # git lists the one that wins last


def git_folders(folder: Path) -> tuple[Path, Path]:
    """A checkout's own git folder, and the one it shares with the clone's other worktrees.

    They differ only in a worktree. Read from the files git keeps for this, without starting git.
    """
    dot_git = folder / ".git"
    own = dot_git
    if dot_git.is_file():
        own = folder / dot_git.read_text(encoding="utf-8").strip().removeprefix("gitdir:").strip()
    pointer = own / "commondir"
    shared = own / pointer.read_text(encoding="utf-8").strip() if pointer.is_file() else own
    if not (shared / "HEAD").is_file():
        # git would go on to look in the folders above, and could read another repository.
        raise CommandError("its .git is damaged, or points to a folder that doesn't exist")
    return own.resolve(), shared.resolve()


def parse_origin(url: str) -> dict[str, str]:
    """Name the repository behind a remote URL. Credentials in the URL are never returned."""
    scheme, separator, rest = url.strip().rpartition("://")
    rest = re.sub(r"^[^/]*@", "", rest)
    if separator:
        rest = re.sub(r"^([^/:]+):\d+/", r"\1/", rest)  # a port; without a scheme it would be a folder
    path = urllib.parse.unquote(rest).rstrip("/")
    # Azure DevOps leaves the project out when it has the repository's name.
    azure_path = r"(?:(?P<project>(?!_git/)[^/]+)/)?_git/(?:_optimized/|_full/)?(?P<repo>[^/]+)$"
    patterns = (
        r"dev\.azure\.com/(?P<org>[^/]+)/" + azure_path,
        r"(?P<org>[^./]+)\.visualstudio\.com/(?:DefaultCollection/)?" + azure_path,
        r"(?:ssh\.dev\.azure|vs-ssh\.visualstudio)\.com[:/]v3/(?P<org>[^/]+)/(?P<project>[^/]+)/(?P<repo>[^/]+)$",
    )
    for pattern in patterns:
        match = re.match(pattern, path, re.IGNORECASE)
        if match:
            return {"host": "azure-devops", **match.groupdict(), "project": match["project"] or match["repo"]}
    # "github.com-work" is the usual form of an SSH host alias for a second account.
    match = re.match(r"(?:www\.|ssh\.)?github\.com(?:-[\w.-]+)?[:/](?P<org>[^/]+)/(?P<repo>[^/]+?)(?:\.git)?$", path,
                     re.IGNORECASE)
    if match:
        return {"host": "github", "project": "", **match.groupdict()}
    return {}


def default_root(here: Path) -> Path:
    """The folder that holds the current clone, or the current folder outside a repository."""
    for folder in (here, *here.parents):
        if not (folder / ".git").exists():
            continue
        own, shared = git_folders(folder)
        if own != shared:  # a worktree: use the place of its clone, which can be a bare repository
            return shared.parent.parent if shared.name == ".git" else shared.parent
        if any(x.name == "modules" and x.parent.name == ".git" for x in own.parents):
            continue  # a submodule: use the repository that holds it
        return folder.parent
    return here


def read_commits(folder: Path, start: datetime, end: datetime, mine: set[str]) -> dict[tuple[int, str], str]:
    """The person's commits on any branch, by author time and subject."""
    # --since tests the commit date, which is normally never before the author date.
    # The author date decides, so rebasing old work doesn't count as doing it again.
    # Everything ends in NUL, the one character a commit can't hold.
    fields = git(folder, "log", "-z", "--exclude=refs/stash", "--exclude=refs/notes/*", "--all", "--no-merges",
                 "--no-show-signature", "--encoding=UTF-8", f"--since={utc(start)}",
                 "--format=%H%x00%an%x00%ae%x00%at%x00%s").split("\0")
    commits = {}
    for sha, name, email, authored, subject in zip(*(fields[x::5] for x in range(5))):
        seconds = int(authored or 0)
        if start.timestamp() <= seconds < end.timestamp() and {name.lower(), email.lower()} & mine:
            commits.setdefault((seconds, subject), sha)
    return commits


def newest_tag(folder: Path) -> tuple[int, str]:
    listed = git(folder, "for-each-ref", "--sort=-creatordate", "--count=1",
                 "--format=%(creatordate:unix) %(refname:short)", "refs/tags").strip()
    seconds, _, name = listed.partition(" ")
    return (int(seconds), name) if seconds.isdigit() else (0, "")


def read_clone(folder: Path, start: datetime, end: datetime, authors: set[str]) -> tuple[Clone, str]:
    """What could be read of one clone, and the problem if that isn't all of it."""
    clone = Clone(folder.name, {})
    try:
        config = identity_and_origin(folder)
        clone.origin = parse_origin(config.get("remote.origin.url", ""))
        clone.name = clone.origin.get("repo") or folder.name
        mine = authors | {config.get(key, "").lower() for key in ("user.email", "user.name")} - {""}
        if not mine:
            return clone, NO_IDENTITY
        clone.commits = read_commits(folder, start, end, mine)
        if clone.commits:
            clone.tag = newest_tag(folder)
    except (CommandError, OSError, ValueError) as error:
        return clone, str(error)
    return clone, ""


def find_clones(root: Path) -> tuple[list[Path], list[tuple[str, str]]]:
    """One folder for each clone directly under root, and the folders with a problem.

    A clone's worktrees are left out, since any one of them shows the commits of all.
    """
    clones: dict[Path, Path] = {}
    problems = []
    for folder in sorted(root.iterdir()):
        try:
            (folder / ".git").stat()
            _, shared = git_folders(folder)
        except (FileNotFoundError, NotADirectoryError):
            continue
        except (CommandError, OSError, ValueError) as error:
            problems.append((folder.name, str(error)))
            continue
        if shared not in clones or shared.parent == folder.resolve():  # prefer the clone to its worktrees
            clones[shared] = folder
    return list(clones.values()), problems


def collect_commits(root: Path, start: datetime, end: datetime,
                    authors: set[str]) -> tuple[list[Clone], list[tuple[str, str]]]:
    """One entry for each repository, also without commits, and the folders with a problem."""
    folders, problems = find_clones(root)
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda x: read_clone(x, start, end, authors), folders))
    problems += [(folder.name, problem) for folder, (_, problem) in zip(folders, results) if problem]

    repos: dict[tuple, Clone] = {}
    for folder, (clone, _) in zip(folders, results):
        origin = clone.origin
        key = tuple(origin[x].lower() for x in ("host", "org", "project", "repo")) if origin else (folder,)
        repo = repos.setdefault(key, clone)
        repo.commits = {**clone.commits, **repo.commits}
        repo.tag = max(repo.tag, clone.tag)
    return sorted(repos.values(), key=lambda x: x.name.lower()), problems


def github_events(pull: dict, start: datetime, end: datetime) -> list[str]:
    """What happened to a pull request in the window: opened, merged or closed."""
    def inside(stamp: str) -> bool:
        return utc(start) <= stamp < utc(end)

    events = ["opened"] if inside(pull["createdAt"]) else []
    if pull["state"] in ("merged", "closed") and inside(pull["closedAt"]):
        events.append(pull["state"])
    return events


def collect_github(start: datetime, end: datetime, cloned: set[str]) -> tuple[list[str], list[str], list[str]]:
    """Pull requests in cloned repositories, those in any other repository, and problems.

    cloned holds names without an owner, so that a pull request from a fork to the original counts too.
    """
    try:
        # Oldest first, so that a full page holds the ones nearest the window.
        found = json.loads(run(["gh", "search", "prs", "--author", "@me", "--updated", f">={utc(start)}",
                                "--sort", "updated", "--order", "asc", "--limit", str(GITHUB_LIMIT), "--json",
                                "number,title,state,isDraft,createdAt,closedAt,repository"]))
    except (CommandError, ValueError) as error:
        return [], [], [f"GitHub pull requests: {error}"]
    problems = []
    if len(found) >= GITHUB_LIMIT:
        problems.append(f"GitHub pull requests: only the first {GITHUB_LIMIT} were read; there may be more")
    here: list[str] = []
    elsewhere: list[str] = []
    for pull in sorted(found, key=lambda x: (x["repository"]["nameWithOwner"], x["number"])):
        events = github_events(pull, start, end)
        if events:
            now = "draft" if pull["isDraft"] and pull["state"] == "open" else pull["state"]
            full_name = pull["repository"]["nameWithOwner"]
            (here if full_name.split("/")[-1].lower() in cloned else elsewhere).append(
                f"{full_name}#{pull['number']} [{' and '.join(events)} in window; now {now}] "
                f"{pull['title'][:TEXT_WIDTH]}")
    return here, elsewhere, problems


def grouped(problems: list[tuple[str, str]]) -> list[str]:
    """One line for each different problem, with the folders that have it."""
    folders: dict[str, list[str]] = {}
    for folder, problem in problems:
        folders.setdefault(problem, []).append(folder)
    return [f"{', '.join(names)}: {problem}" for problem, names in folders.items()]


def printable(text: str) -> str:
    """Without characters that could move the cursor, break a line or reorder the text."""
    return "".join(x if x.isprintable() else " " for x in text)


def render(root: Path, start: datetime, end: datetime, repos: list[Clone], pulls: list[str], elsewhere: list[str],
           problems: list[str]) -> str:
    last = end - timedelta(seconds=1)
    days = f"{start:%A %Y-%m-%d}" + ("" if last.date() == start.date() else f" to {last:%A %Y-%m-%d}")
    out = [f"WINDOW {days} (local)", f"UTC {utc(start)} to {utc(end)} (end not included)",
           f"FOLDER {root} ({len(repos)} repositories)", "", "AZURE DEVOPS PROJECTS"]
    projects = sorted({(x.origin["org"], x.origin["project"]) for x in repos if x.origin.get("host") == "azure-devops"})
    out += [f"{org} / {project}" for org, project in projects] or ["none"]
    active = [x for x in repos if x.commits]
    out += ["", f"COMMITS {sum(len(x.commits) for x in active)}"]
    for repo in active:
        seconds, tag = repo.tag
        out.append(f"== {repo.name}" + (f" | newest local tag {tag} ({local(seconds):%Y-%m-%d})" if tag else ""))
        for (authored, subject), sha in sorted(repo.commits.items()):
            out.append(f"{sha[:8]} {local(authored):%a %H:%M} {subject[:TEXT_WIDTH]}")
    if pulls:
        out += ["", f"GITHUB PULL REQUESTS {len(pulls)}", *pulls]
    if elsewhere:
        out += ["", f"GITHUB PULL REQUESTS IN REPOSITORIES NOT CLONED HERE {len(elsewhere)}", *elsewhere]
    if problems:
        out += ["", "PROBLEMS", *problems]
    return "\n".join(printable(x) for x in out)


def past_date(text: str) -> date:
    try:
        day = date.fromisoformat(text)
    except ValueError:
        raise argparse.ArgumentTypeError(f"not a date like 2026-03-04: {text}") from None
    if not EARLIEST_DATE <= day <= date.today():
        raise argparse.ArgumentTypeError(f"in the future, or before {EARLIEST_DATE}: {text}")
    return day


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Print one person's commits and GitHub pull requests in a time window.")
    parser.add_argument("--date", type=past_date, help="one day, YYYY-MM-DD; default: since the last workday")
    parser.add_argument("--root", type=Path, help="folder that holds your clones; default: the current clone's parent")
    parser.add_argument("--author", action="append", default=[], help="another name or email you commit with")
    parser.add_argument("--no-github", action="store_true", help="leave out GitHub pull requests")
    args = parser.parse_args(argv)
    start, end = window(args.date, date.today())
    try:
        root = (args.root.expanduser() if args.root else default_root(Path.cwd())).resolve()
        repos, clone_problems = collect_commits(root, start, end, {x.lower() for x in args.author} - {""})
    except (CommandError, OSError, RuntimeError, ValueError) as error:
        parser.error(f"can't tell where your clones are; name their folder with --root ({error})")

    problems = grouped(clone_problems)
    if not repos:
        problems.append(f"no git repositories could be read directly under {root}")
    pulls: list[str] = []
    elsewhere: list[str] = []
    if not args.no_github:
        # The folder's name stands in for a clone that couldn't be read or whose origin isn't recognized.
        cloned = {x.name.lower() for x in repos} | {folder.lower() for folder, _ in clone_problems}
        pulls, elsewhere, github_problems = collect_github(start, end, cloned)
        problems += github_problems
    sys.stdout.reconfigure(encoding="utf-8")
    print(render(root, start, end, repos, pulls, elsewhere, problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
