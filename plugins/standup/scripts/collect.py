#!/usr/bin/env python3
"""Print what one person did in a time window: commits in every local clone, and GitHub pull requests.

    python collect.py [--date YYYY-MM-DD] [--root DIR] [--author NAME_OR_EMAIL]... [--no-github]

Without --date, the window runs from the start of the last workday (Monday to Friday) to the start of
today, so on a Monday it covers Friday and the weekend. With --date it is that one day. Local time.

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
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path

GITHUB_LIMIT = 200
SUBJECT_WIDTH = 160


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


def run(command: list[str], timeout: int = 120) -> str:
    """The command's output. Raises RuntimeError with one line that says what went wrong."""
    env = {**os.environ, "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0"}
    try:
        done = subprocess.run(command, capture_output=True, text=True, encoding="utf-8", errors="replace",
                              stdin=subprocess.DEVNULL, timeout=timeout, env=env)
    except FileNotFoundError:
        raise RuntimeError(f"{command[0]} is not installed") from None
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{command[0]} gave no answer in {timeout} s") from None
    if done.returncode != 0:
        lines = done.stderr.strip().splitlines()
        raise RuntimeError(lines[-1] if lines else f"{command[0]} exited with {done.returncode}")
    return done.stdout


def git(folder: Path, *args: str) -> str:
    return run(["git", "-C", str(folder), *args])


def settings(folder: Path) -> dict[str, str]:
    """The identity and origin that apply in a clone. One git call, since starting git is slow on Windows."""
    try:
        listed = git(folder, "config", "--get-regexp", r"^(user\.(name|email)|remote\.origin\.url)$")
    except RuntimeError:  # none of them is set
        return {}
    pairs = (line.partition(" ") for line in listed.splitlines())
    return {key.lower(): value for key, _, value in pairs}  # git lists the one that wins last


def common_dir(folder: Path) -> Path:
    """The .git folder that a clone and all its worktrees share, read from the files git keeps for it."""
    dot_git = folder / ".git"
    if dot_git.is_dir():
        return dot_git.resolve()
    git_dir = folder / dot_git.read_text(encoding="utf-8").strip().removeprefix("gitdir:").strip()
    pointer = git_dir / "commondir"
    if pointer.is_file():
        git_dir = git_dir / pointer.read_text(encoding="utf-8").strip()
    if not git_dir.is_dir():
        raise RuntimeError("its .git file points to a folder that doesn't exist")
    return git_dir.resolve()


def parse_origin(url: str) -> dict[str, str]:
    """Name the repository behind a remote URL. Credentials in the URL are never returned."""
    path = urllib.parse.unquote(re.sub(r"^[a-z+]+://", "", url.strip()))
    path = re.sub(r"^[^/@]*@", "", path).rstrip("/")
    patterns = (
        r"dev\.azure\.com/(?P<org>[^/]+)/(?P<project>[^/]+)/_git/(?P<repo>[^/]+)$",
        r"(?P<org>[^./]+)\.visualstudio\.com/(?:DefaultCollection/)?(?P<project>[^/]+)/_git/(?P<repo>[^/]+)$",
        r"ssh\.dev\.azure\.com:v3/(?P<org>[^/]+)/(?P<project>[^/]+)/(?P<repo>[^/]+)$",
    )
    for pattern in patterns:
        match = re.match(pattern, path, re.IGNORECASE)
        if match:
            return {"host": "azure-devops", **match.groupdict()}
    match = re.match(r"github\.com[:/](?P<org>[^/]+)/(?P<repo>[^/]+?)(?:\.git)?$", path, re.IGNORECASE)
    if match:
        return {"host": "github", "project": "", **match.groupdict()}
    return {}


def default_root() -> Path:
    """The folder that holds the current clone, or the current folder outside a repository."""
    here = Path.cwd()
    for folder in (here, *here.parents):
        if (folder / ".git").exists():
            return common_dir(folder).parent.parent
    return here


def read_clone(folder: Path, start: datetime, end: datetime, authors: set[str]) -> dict:
    """The author's commits on any branch of one clone, with its origin and newest tag."""
    config = settings(folder)
    mine = authors | {config.get(key, "").lower() for key in ("user.email", "user.name")}
    mine.discard("")
    # --since tests the commit date, which is normally never before the author date.
    # The author date decides, so rebasing old work doesn't count as doing it again.
    log = git(folder, "log", "--exclude=refs/stash", "--all", "--no-merges", f"--since={utc(start)}",
              "--format=%H%x1f%an%x1f%ae%x1f%aI%x1f%s")
    commits = []
    for line in log.splitlines():
        sha, name, email, authored, subject = line.split("\x1f", 4)
        # Python 3.9 and 3.10 can't read the "Z" that git writes for UTC.
        when = datetime.fromisoformat(authored.replace("Z", "+00:00"))
        if start <= when < end and {name.lower(), email.lower()} & mine:
            commits.append((sha, when, subject))
    tag = ""
    if commits:
        tag = git(folder, "for-each-ref", "--sort=-creatordate", "--count=1",
                  "--format=%(refname:short) (%(creatordate:short))", "refs/tags").strip()
    origin = parse_origin(config.get("remote.origin.url", ""))
    return {"name": origin.get("repo") or folder.name, "origin": origin, "commits": commits, "tag": tag}


def collect_commits(root: Path, start: datetime, end: datetime, authors: set[str]) -> tuple[list[dict], list[str]]:
    """One entry per repository, also without commits. Worktrees and second clones don't repeat a commit."""
    problems: list[str] = []
    folders = sorted(x for x in root.iterdir() if (x / ".git").exists())
    if not folders:
        problems.append(f"no git repositories directly under {root}")

    def attempt(action, folder: Path):
        try:
            return action(folder)
        except (RuntimeError, OSError, ValueError) as error:
            problems.append(f"{folder.name}: {error}")
            return None

    with ThreadPoolExecutor(max_workers=8) as pool:
        shared = list(pool.map(lambda x: attempt(common_dir, x), folders))
        clones = {key: folder for key, folder in zip(shared, folders) if key is not None}
        results = list(pool.map(lambda x: attempt(lambda y: read_clone(y, start, end, authors), x), clones.values()))

    repos: dict[tuple, dict] = {}
    for result in filter(None, results):
        origin = result["origin"]
        key = tuple(origin[x].lower() for x in ("host", "org", "project", "repo")) if origin else (result["name"],)
        repo = repos.setdefault(key, {**result, "commits": {}})
        repo["commits"].update({sha: (when, subject) for sha, when, subject in result["commits"]})
        repo["tag"] = repo["tag"] or result["tag"]
    return sorted(repos.values(), key=lambda x: x["name"].lower()), problems


def github_events(pull: dict, start: datetime, end: datetime) -> list[str]:
    """What happened to a pull request in the window: opened, merged or closed."""
    def inside(stamp: str) -> bool:
        return bool(stamp) and utc(start) <= stamp < utc(end)

    events = ["opened"] if inside(pull["createdAt"]) else []
    if pull["state"] in ("merged", "closed") and inside(pull["closedAt"]):
        events.append(pull["state"])
    return events


def collect_github(start: datetime, end: datetime, cloned: set[str]) -> tuple[list[str], list[str], list[str]]:
    """Pull requests in cloned repositories, those in any other repository, and problems."""
    try:
        found = json.loads(run(["gh", "search", "prs", "--author", "@me", "--updated", f">={utc(start)}",
                                "--limit", str(GITHUB_LIMIT), "--json",
                                "number,title,state,isDraft,createdAt,closedAt,repository"]))
    except (RuntimeError, ValueError) as error:
        return [], [], [f"GitHub pull requests: {error}"]
    problems = []
    if len(found) == GITHUB_LIMIT:
        problems.append(f"GitHub returned its first {GITHUB_LIMIT} pull requests; there may be more")
    here: list[str] = []
    elsewhere: list[str] = []
    for pull in sorted(found, key=lambda x: (x["repository"]["nameWithOwner"], x["number"])):
        events = github_events(pull, start, end)
        if events:
            now = "draft" if pull["isDraft"] and pull["state"] == "open" else pull["state"]
            name = pull["repository"]["nameWithOwner"]
            (here if name.lower() in cloned else elsewhere).append(
                f"{name}#{pull['number']} [{' and '.join(events)} in window; now {now}] {pull['title']}")
    return here, elsewhere, problems


def render(start: datetime, end: datetime, repos: list[dict], pulls: list[str], elsewhere: list[str],
           problems: list[str]) -> str:
    repos = [x for x in repos if x["commits"]]
    last = end - timedelta(seconds=1)
    days = f"{start:%A %Y-%m-%d}" + ("" if last.date() == start.date() else f" to {last:%A %Y-%m-%d}")
    out = [f"WINDOW {days} (local)", f"UTC {utc(start)} to {utc(end)} (end not included)", ""]
    projects = sorted({(x["origin"]["org"], x["origin"]["project"]) for x in repos
                       if x["origin"].get("host") == "azure-devops"})
    out.append("AZURE DEVOPS PROJECTS")
    out += [f"{org} / {project}" for org, project in projects] or ["none"]
    out += ["", f"COMMITS {sum(len(x['commits']) for x in repos)}"]
    for repo in repos:
        out.append(f"== {repo['name']}" + (f" | newest local tag {repo['tag']}" if repo["tag"] else ""))
        for sha, (when, subject) in sorted(repo["commits"].items(), key=lambda x: x[1][0]):
            out.append(f"{sha[:8]} {when.astimezone():%a %H:%M} {subject[:SUBJECT_WIDTH]}")
    if pulls:
        out += ["", f"GITHUB PULL REQUESTS {len(pulls)}", *pulls]
    if elsewhere:
        out += ["", f"GITHUB PULL REQUESTS IN REPOSITORIES NOT CLONED HERE {len(elsewhere)}", *elsewhere]
    if problems:
        out += ["", "PROBLEMS", *problems]
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Print one person's commits and GitHub pull requests in a time window.")
    parser.add_argument("--date", type=date.fromisoformat, help="one day, YYYY-MM-DD; default: since the last workday")
    parser.add_argument("--root", type=Path, help="folder that holds your clones; default: the current clone's parent")
    parser.add_argument("--author", action="append", default=[], help="another name or email you commit with")
    parser.add_argument("--no-github", action="store_true", help="leave out GitHub pull requests")
    args = parser.parse_args(argv)
    root = (args.root or default_root()).expanduser()
    if not root.is_dir():
        parser.error(f"--root is not a folder: {root}")

    start, end = window(args.date, date.today())
    repos, problems = collect_commits(root, start, end, {x.lower() for x in args.author})
    pulls: list[str] = []
    elsewhere: list[str] = []
    if not args.no_github:
        cloned = {f"{x['origin']['org']}/{x['origin']['repo']}".lower() for x in repos
                  if x["origin"].get("host") == "github"}
        pulls, elsewhere, github_problems = collect_github(start, end, cloned)
        problems += github_problems
    sys.stdout.reconfigure(encoding="utf-8")
    print(render(start, end, repos, pulls, elsewhere, problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
