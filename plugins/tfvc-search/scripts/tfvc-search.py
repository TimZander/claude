#!/usr/bin/env python3
"""
tfvc-search: search and read Azure DevOps TFVC content via REST.

Subcommands:
    grep              Recursive regex search under a TFVC scope path
    read              Fetch the full content of a single TFVC item
    ls                List files/folders under a TFVC path
    changeset         Show metadata for a TFVC changeset (author, date, comment)
    changeset-files   List files changed in a TFVC changeset
    clear-cache       Delete the file contents that grep has cached on this machine

Auth: picks up existing `az` CLI credentials via
`az account get-access-token --resource <ADO>`. Run `az login` first if unauthenticated.
"""

import argparse
import concurrent.futures
import errno
import http.client
import itertools
import json
import os
import re
import shutil
import socket
import sqlite3
import ssl
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
from collections import deque
from concurrent.futures import Future, ThreadPoolExecutor
from fnmatch import fnmatch
from functools import lru_cache
from pathlib import Path

ADO_RESOURCE_ID = "499b84ac-1321-427f-aa17-267ca6975798"
DEFAULT_API_VERSION = "7.1"
# Azure DevOps can hold a throttled request for up to 30 seconds before it answers.
DEFAULT_HTTP_TIMEOUT = 60
AZ_TIMEOUT_SECONDS = 60
DEFAULT_WORKERS = 16
MAX_WORKERS = 32
QUEUED_FILES_PER_WORKER = 4
# About 7 minutes of downloading, so a search ends inside a 10-minute command limit.
DEFAULT_MAX_FILES = 30000
PROGRESS_INTERVAL_SECONDS = 10
MAX_ATTEMPTS = 3
# Being told to slow down is not a failure, so throttled requests get more attempts.
MAX_THROTTLED_ATTEMPTS = 20
MAX_BACKOFF_SECONDS = 30
# When this many files in a row fail this way, the server or the network is down.
MAX_FAILURES_IN_A_ROW = 10
# On Windows, Ctrl-C is handled only between waits, so long waits are split into steps.
WAIT_STEP_SECONDS = 0.5
# Azure DevOps measures usage over 5 minutes, so it has no reason to ask for a longer pause.
MAX_PAUSE_SECONDS = 300
# Throttling and gateway errors that a later attempt can clear.
TRANSIENT_HTTP_CODES = (429, 502, 503, 504)
# socket.timeout became an alias of TimeoutError only in Python 3.10.
TRANSIENT_NETWORK_ERRORS = (
    TimeoutError, socket.timeout, ConnectionError, socket.gaierror, ssl.SSLError, http.client.HTTPException,
)
# These arrive as a plain OSError, for example while a VPN reconnects.
TRANSIENT_ERRNOS = (errno.ENETDOWN, errno.ENETUNREACH, errno.EHOSTUNREACH)
# grep's exit code when some files could not be read.
EXIT_INCOMPLETE = 3

_token_lock = threading.Lock()


def _log(message):
    """Print a status line to stderr at once, so stdout holds only results. One write per
    line keeps messages from parallel workers apart."""
    sys.stderr.write(message + "\n")
    sys.stderr.flush()


class SearchStopped(Exception):
    """Ends a worker's request because the search it belongs to is over."""


class RequestGate:
    """What parallel workers share: a pause that Azure DevOps asked for, the number of
    failures in a row, and whether the search is over."""

    def __init__(self):
        self._lock = threading.Lock()
        self._stopped = threading.Event()
        self._resume_at = 0.0
        self._last_retry_note = None
        self._failures_in_a_row = 0
        # Why a worker ended the search, or None.
        self.failure = None

    def wait(self):
        """Return when requests may be sent. Raises SearchStopped once the search is over."""
        while True:
            left = self._resume_at - time.monotonic()
            if left <= 0:
                break
            self.sleep(left)
        self.check()

    def check(self):
        if self._stopped.is_set():
            raise SearchStopped()

    def sleep(self, seconds):
        end = time.monotonic() + seconds
        while True:
            left = end - time.monotonic()
            if self._stopped.wait(max(0, min(left, WAIT_STEP_SECONDS))):
                raise SearchStopped()
            if left <= WAIT_STEP_SECONDS:
                return

    def pause(self, seconds):
        """Send no request for `seconds`, from any worker."""
        now = time.monotonic()
        with self._lock:
            # Workers throttled together ask for nearly the same pause: report it once.
            is_news = now + seconds > max(self._resume_at, now) + 1
            self._resume_at = max(self._resume_at, now + seconds)
        if is_news:
            _log(f"Azure DevOps asked for a pause: waiting {seconds:.0f}s")

    def note_retry(self, message):
        """Log a retry, at most once per PROGRESS_INTERVAL_SECONDS across all workers."""
        now = time.monotonic()
        with self._lock:
            if self._last_retry_note is not None and now - self._last_retry_note < PROGRESS_INTERVAL_SECONDS:
                return
            self._last_retry_note = now
        _log(message)

    def answered(self):
        """The server answered a request, so it is not down."""
        with self._lock:
            self._failures_in_a_row = 0

    def failed(self):
        """Count a file given up on. True once the server or the network must be down."""
        with self._lock:
            self._failures_in_a_row += 1
            return self._failures_in_a_row >= MAX_FAILURES_IN_A_ROW

    def stop(self, failure=None):
        """End the search. `failure` is the error to report, if there was one."""
        with self._lock:
            self.failure = self.failure or failure
        self._stopped.set()


# main() gives each command its own gate, so stopping one search can't affect the next.
_gate = RequestGate()


def _wait_for(future, seconds=float("inf")):
    """Wait until `future` is done or `seconds` have passed, in steps short enough for Ctrl-C."""
    end = time.monotonic() + seconds
    while not future.done():
        left = end - time.monotonic()
        if left <= 0:
            return
        concurrent.futures.wait([future], timeout=min(left, WAIT_STEP_SECONDS))


def _run_az(command):
    """Run `az`, giving up after AZ_TIMEOUT_SECONDS.

    subprocess.run's own timeout is not enough: on Windows `az` is a batch file, and
    killing it leaves its child holding the output pipes, which subprocess.run waits for.
    """
    outcome = Future()

    def run():
        try:
            outcome.set_result(subprocess.run(
                command, stdin=subprocess.DEVNULL, capture_output=True, text=True, check=True,
            ))
        except Exception as e:
            outcome.set_exception(e)

    threading.Thread(target=run, daemon=True).start()
    _wait_for(outcome, AZ_TIMEOUT_SECONDS)
    return outcome.result(timeout=0)


@lru_cache(maxsize=1)
def get_access_token():
    # Resolve via shutil.which so PATHEXT is honored on Windows — subprocess.run(["az", ...])
    # won't find `az.cmd` by its base name alone, even though shells do.
    az = shutil.which("az")
    if az is None:
        sys.exit("Error: 'az' CLI not found in PATH. Install the Azure CLI or ensure 'az' is available.")
    try:
        result = _run_az([
            az, "account", "get-access-token",
            "--resource", ADO_RESOURCE_ID,
            "--query", "accessToken",
            "-o", "tsv",
        ])
        return result.stdout.strip()
    except concurrent.futures.TimeoutError:
        sys.exit(f"Error: 'az account get-access-token' did not finish within {AZ_TIMEOUT_SECONDS}s.")
    except subprocess.CalledProcessError as e:
        sys.exit(
            "Error: 'az account get-access-token' failed.\n"
            f"stderr: {e.stderr.strip()}\n"
            "Hint: run 'az login' if you are not authenticated."
        )


def _tfvc_items_base_url(org, project):
    """Build the /_apis/tfvc/items base URL with org and project URL-encoded."""
    return (
        f"https://dev.azure.com/{urllib.parse.quote(org, safe='')}"
        f"/{urllib.parse.quote(project, safe='')}/_apis/tfvc/items"
    )


def _tfvc_changeset_url(org, changeset_id):
    """Build the org-scoped base URL for a TFVC changeset.

    Changeset endpoints are org-scoped, not project-scoped — inserting the project
    segment returns a 404 from ADO.
    """
    return (
        f"https://dev.azure.com/{urllib.parse.quote(org, safe='')}"
        f"/_apis/tfvc/changesets/{changeset_id}"
    )


def _current_token(gate):
    """Return the cached token. The lock stops parallel workers from each starting `az`.

    If `az` fails, the search is over: workers in line for the lock must not start it again."""
    with _token_lock:
        gate.check()
        try:
            return get_access_token()
        except SystemExit as e:
            gate.stop(e.code)
            raise


def _discard_token(token):
    """Drop `token` from the cache, unless another worker has already dropped or replaced it."""
    with _token_lock:
        if get_access_token.cache_info().currsize and get_access_token() == token:
            get_access_token.cache_clear()


def _retry_after(headers):
    """Seconds the server asked to wait, up to MAX_PAUSE_SECONDS. 0 when it gave no number."""
    value = headers.get("Retry-After") if headers else None
    try:
        return max(0, min(float(value), MAX_PAUSE_SECONDS)) if value else 0
    except ValueError:
        return 0


def _sign_in_page(resp):
    """Describe the answer if it is a sign-in page or another host's page. None if it is content."""
    final = urllib.parse.urlsplit(resp.geturl())
    host = final.hostname or ""
    # Azure DevOps can answer rejected credentials with a 203 and a sign-in page, not a 401.
    if resp.status == 203 or "/_signin" in final.path.lower():
        return f"{resp.status}, a sign-in page"
    if not (host == "dev.azure.com" or host.endswith(".visualstudio.com")):
        return f"{resp.status}, a page from {host}"
    return None


def _error_body(error):
    """The body of an HTTPError. Reading it can fail like any other read; that must not
    replace the error being reported."""
    try:
        return error.read().decode("utf-8", errors="replace") if error.fp else ""
    except (OSError, http.client.HTTPException) as e:
        return f"(body not readable: {e!r})"


def _end_search(gate, message):
    gate.stop(message)
    sys.exit(message)


def _ado_request(url, accept, *, fatal=True):
    """GET a TFVC URL. Returns response bytes on success, or None on error when fatal=False.
    When fatal=True (default), exits the process on any HTTP/network error.

    Throttling, gateway errors, timeouts and dropped connections are retried. Rejected
    credentials get one new token, because a long search can outlive the token it started
    with. The process exits even when fatal=False if the credentials are rejected again, or
    if many files in a row fail: no other file could be read either."""
    gate = _gate
    renewed = False
    attempts = 0
    throttled = 0
    while True:
        token = _current_token(gate)
        gate.wait()
        req = urllib.request.Request(
            url,
            headers={
                "Accept": accept,
                # Ask for a 401 instead of a redirect to a sign-in page.
                "X-TFS-FedAuthRedirect": "Suppress",
            },
        )
        # Not sent on after a redirect, which could lead to another host.
        req.add_unredirected_header("Authorization", f"Bearer {token}")
        rejected = None
        code = None
        try:
            with urllib.request.urlopen(req, timeout=DEFAULT_HTTP_TIMEOUT) as resp:
                content = resp.read()
                # Azure DevOps also sends Retry-After on successes, before it starts refusing.
                pause = _retry_after(resp.headers)
                rejected = _sign_in_page(resp)
                if rejected is None:
                    gate.pause(pause)
                    gate.answered()
                    return content
        except urllib.error.HTTPError as e:
            code = e.code
            pause = _retry_after(e.headers)
            reason = f"{code} {e.reason}"
            retryable = code in TRANSIENT_HTTP_CODES
            msg = f"Error: TFVC API call failed: {reason}\nURL: {url}\nResponse: {_error_body(e)}"
            if code == 401:
                rejected = reason
            e.close()
        except (OSError, http.client.HTTPException) as e:
            # URLError wraps connection failures; a timeout or dropped connection while
            # reading the body arrives unwrapped.
            reason = e.reason if isinstance(e, urllib.error.URLError) else e
            retryable = (
                isinstance(reason, TRANSIENT_NETWORK_ERRORS) or getattr(reason, "errno", None) in TRANSIENT_ERRNOS
            ) and not isinstance(reason, ssl.SSLCertVerificationError)
            pause = 0
            msg = f"Error: TFVC API call failed to reach server: {reason!r}\nURL: {url}"
        gate.pause(pause)
        if rejected:
            if renewed:
                _end_search(gate, f"Error: Azure DevOps rejected the credentials twice ({rejected}). Run 'az login'.")
            renewed = True
            _discard_token(token)
            continue
        if not retryable:
            break
        if code == 429 or pause:
            throttled += 1
            tries, limit = throttled, MAX_THROTTLED_ATTEMPTS
        else:
            attempts += 1
            tries, limit = attempts, MAX_ATTEMPTS
        if tries == limit:
            break
        gate.note_retry(f"Retrying after a failed request ({reason})")
        if not pause:
            gate.sleep(min(2 ** (tries - 1), MAX_BACKOFF_SECONDS))
    if fatal:
        sys.exit(msg)
    _log(msg)
    # A 403 or 404 is about one file. Anything else can be the server or the network.
    if code is not None and code < 500 and code != 429:
        gate.answered()
    elif gate.failed():
        _end_search(gate, f"Error: {MAX_FAILURES_IN_A_ROW} files in a row could not be read, so the search stopped.")
    return None


def tfvc_items_list(org, project, scope_path, recursion_level):
    """Enumerate items under a scope. Returns list of item dicts with at least 'path' and 'isFolder'."""
    base_url = _tfvc_items_base_url(org, project)
    query = urllib.parse.urlencode({
        "scopePath": scope_path,
        "recursionLevel": recursion_level,
        "api-version": DEFAULT_API_VERSION,
    })
    data = json.loads(_ado_request(f"{base_url}?{query}", "application/json").decode("utf-8"))
    return data.get("value", [])


def tfvc_item_content(org, project, path, *, fatal=True):
    """Fetch raw content of a single TFVC item. Returns decoded text, or None when fatal=False and the fetch fails."""
    base_url = _tfvc_items_base_url(org, project)
    query = urllib.parse.urlencode({"path": path, "api-version": DEFAULT_API_VERSION})
    raw = _ado_request(f"{base_url}?{query}", "text/plain", fatal=fatal)
    if raw is None:
        return None
    return _decode_content(raw)


def _decode_content(raw):
    """Decode TFVC content bytes — handles UTF-8 BOM, UTF-16 BOM, and raw UTF-8."""
    # UTF-8 BOM: strip it so line-anchored regex (e.g., `^CREATE PROC`) still matches line 1.
    if raw.startswith(b"\xef\xbb\xbf"):
        raw = raw[3:]
    # UTF-16 BOM (LE or BE): 'utf-16' codec autodetects endianness and strips the BOM.
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return raw.decode("utf-16", errors="replace")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("utf-8", errors="replace")


def _paths_equal_ci(a, b):
    """Compare TFVC paths case-insensitively and ignoring trailing slashes."""
    return a.rstrip("/").lower() == b.rstrip("/").lower()


def _path_is_under(inner, outer):
    """True if `inner` is `outer` or a descendant of it, case-insensitively.

    Uses a path-boundary check so that `--mirror-prefix '$/Foo'` does NOT incorrectly
    match `--scope '$/Foobar'` — the boundary must be end-of-string or a separator.
    """
    inner_n = inner.rstrip("/").lower()
    outer_n = outer.rstrip("/").lower()
    return inner_n == outer_n or inner_n.startswith(outer_n + "/")


def mirror_lookup(mirror, mirror_prefix, tfvc_path):
    """Return local Path for a TFVC path if the mirror has it, else None."""
    if not (mirror and mirror_prefix):
        return None
    if not _path_is_under(tfvc_path, mirror_prefix):
        return None
    # Strip the prefix case-insensitively — we already know the lowered form matches.
    rel = tfvc_path[len(mirror_prefix):].lstrip("/\\") if len(tfvc_path) > len(mirror_prefix) else ""
    local = Path(mirror) / rel if rel else Path(mirror)
    return local if local.is_file() else None


def _cache_dir():
    """Folder of the content cache. ~/.cache is used on Windows too, because a packaged
    parent app can redirect %LOCALAPPDATA% to a private copy.

    Raises ValueError for a relative folder: it could put the cache inside a repository."""
    override = os.environ.get("TFVC_SEARCH_CACHE_DIR")
    base = os.environ.get("XDG_CACHE_HOME")
    if override:
        folder = _local_path(override)
    elif base:
        folder = _local_path(base) / "tfvc-search"
    else:
        # expanduser leaves the "~" in place when there is no home folder.
        folder = Path(os.path.expanduser("~")) / ".cache" / "tfvc-search"
    if not folder.is_absolute():
        raise ValueError(f"no usable cache folder: '{folder}' is not an absolute path")
    return folder


def _local_path(value):
    """A folder from the environment. Git Bash doesn't convert /c/x to C:/x when
    MSYS_NO_PATHCONV is set, and Windows would read it as C:/c/x."""
    if os.name == "nt":
        value = re.sub(r"^/([A-Za-z])(?=/|$)", r"\1:/", value)
    return Path(value)


class ContentCache:
    """File contents from earlier searches, kept with the changeset that last changed each file.

    An entry is used only when its changeset equals the one in the current server listing, so
    a cached search returns the same results as a fresh one. The cache is optional: when it
    can't be read, the search downloads instead, and when it can't be written, the search
    still reads it.
    """

    FILE_NAME = "content.sqlite3"
    BUSY_TIMEOUT_SECONDS = 10
    # Raise this when the table or _decode_content changes, so that old entries are dropped.
    FORMAT = 1

    def __init__(self, org):
        self._org = org.lower()
        self._lock = threading.Lock()
        self._versions = {}
        self._db = None
        self._writable = True

    @property
    def is_open(self):
        return self._db is not None

    def open(self):
        """Connect and load the known versions. Until then the cache holds nothing."""
        try:
            folder = _cache_dir()
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            file = folder / self.FILE_NAME
            # The folder can exist already, readable by others. SQLite gives its other files the same mode.
            file.touch(mode=0o600)
            # Autocommit: each file is saved as it arrives, so a stopped search keeps its work.
            self._db = sqlite3.connect(
                file, timeout=self.BUSY_TIMEOUT_SECONDS, isolation_level=None, check_same_thread=False,
            )
            self._db.execute("PRAGMA journal_mode=WAL")
            self._db.execute("PRAGMA synchronous=NORMAL")
            # Overwrite removed content instead of leaving it in the file.
            self._db.execute("PRAGMA secure_delete=ON")
            if self._format() != self.FORMAT:
                self._create()
            self._versions = dict(self._db.execute("SELECT path, version FROM files WHERE org = ?", (self._org,)))
        except (sqlite3.Error, OSError, ValueError) as e:
            self._disable(e)

    def _format(self):
        return self._db.execute("PRAGMA user_version").fetchone()[0]

    def _create(self):
        self._db.execute("BEGIN IMMEDIATE")
        # Another search may have created the table while this one waited.
        if self._format() != self.FORMAT:
            self._db.execute("DROP TABLE IF EXISTS files")
            self._db.execute(
                "CREATE TABLE files (org TEXT, path TEXT, version INTEGER, content TEXT, PRIMARY KEY (org, path))"
            )
            self._db.execute(f"PRAGMA user_version={self.FORMAT}")
        self._db.execute("COMMIT")

    def forget_missing(self, scope, listed_paths):
        """Remove the entries under `scope` that the server no longer lists."""
        listed = {x.lower() for x in listed_paths}
        gone = [x for x in self._versions if x not in listed and _path_is_under(x, scope)]
        if gone:
            self._write("DELETE FROM files WHERE org = ? AND path = ?", [(self._org, x) for x in gone])

    def has(self, path, version):
        return version is not None and self._versions.get(path.lower()) == version

    def get(self, path, version):
        """Return the content of `path` as of changeset `version`, or None."""
        if not self.has(path, version):
            return None
        with self._lock:
            if self._db is None:
                return None
            try:
                # Check the version again: another search may have replaced the row.
                row = self._db.execute(
                    "SELECT content FROM files WHERE org = ? AND path = ? AND version = ?",
                    (self._org, path.lower(), version),
                ).fetchone()
            except sqlite3.Error as e:
                self._disable(e)
                return None
        return row[0] if row else None

    def put(self, path, version, content):
        if version is not None:
            self._write(
                "INSERT OR REPLACE INTO files (org, path, version, content) VALUES (?, ?, ?, ?)",
                [(self._org, path.lower(), version, content)],
            )

    def _write(self, statement, rows):
        with self._lock:
            if self._db is None or not self._writable:
                return
            try:
                self._db.executemany(statement, rows)
            except sqlite3.Error as e:
                # What is already in the cache can still be read.
                self._writable = False
                _log(f"Warning: this search saves nothing more in the file cache ({e})")

    def close(self):
        with self._lock:
            if self._db is not None:
                self._db.close()
                self._db = None

    def _disable(self, error):
        # SQLite raises the base class itself for a damaged file, and subclasses for locks and full disks.
        damaged = type(error) is sqlite3.DatabaseError
        hint = " Run clear-cache to delete the damaged cache." if damaged else ""
        _log(f"Warning: file cache is off for this search ({error}).{hint}")
        self._versions = {}
        if self._db is not None:
            self._db.close()
            self._db = None


def cmd_clear_cache(_args):
    try:
        folder = _cache_dir()
        # SQLite keeps recent writes in -wal and -shm files beside the database.
        files = [folder / (ContentCache.FILE_NAME + x) for x in ("", "-wal", "-shm")]
        files = [x for x in files if x.exists()]
        size = sum(x.stat().st_size for x in files)
        for file in files:
            file.unlink(missing_ok=True)
    except (OSError, ValueError) as e:
        sys.exit(f"Error: could not delete the cache: {e}\nHint: wait for running searches to finish, then retry.")
    print(f"Cleared {size / 1_000_000:.1f} MB from {folder}" if files else f"No cache in {folder}")


def cmd_ls(args):
    items = tfvc_items_list(
        args.org, args.project, args.scope,
        "Full" if args.recursive else "OneLevel",
    )
    for item in items:
        path = item.get("path") or ""
        # The scope itself is included in the response — skip it to mirror 'ls' semantics.
        if _paths_equal_ci(path, args.scope):
            continue
        suffix = "/" if item.get("isFolder") else ""
        print(f"{path}{suffix}")


def cmd_read(args):
    local = mirror_lookup(args.mirror, args.mirror_prefix, args.path)
    if local is not None:
        sys.stdout.write(_decode_content(local.read_bytes()))
        return
    sys.stdout.write(tfvc_item_content(args.org, args.project, args.path))


def cmd_grep(args):
    try:
        pattern = re.compile(args.pattern)
    except re.error as e:
        sys.exit(f"Error: invalid regex {args.pattern!r}: {e}")

    cache = ContentCache(args.org)
    with _Progress() as progress:
        try:
            paths, load = _mirror_source(args, progress) or _rest_source(args, cache, progress)
            progress.start_search(len(paths))
            for path, content in _load_in_order(paths, load, args.workers):
                progress.record(None if content is None else _emit_matches(path, content, pattern))
        except (SearchStopped, SystemExit) as e:
            if progress.done:
                _log(f"Warning: stopped after {progress.done} of {progress.total} files, so these results are incomplete")
            # A worker can be released before the one that failed is reached in file order.
            sys.exit(_gate.failure if isinstance(e, SearchStopped) else e.code)
        finally:
            # Workers still waiting to retry would otherwise keep going.
            _gate.stop()
            cache.close()
    progress.finish()
    if progress.unreadable:
        sys.exit(EXIT_INCOMPLETE)


def _read_local(path):
    """Decoded content of a mirror file, or None (logged) if it can't be read."""
    try:
        return _decode_content(path.read_bytes())
    except OSError as e:
        _log(f"Error: could not read mirror file: {e}")
        return None


def _mirror_source(args, progress):
    """Return (TFVC paths, load) from the mirror when it covers the whole scope, else None."""
    # _path_is_under enforces both case-insensitivity (TFVC is CI) and a path-segment
    # boundary, so '$/Foo' does NOT match '$/Foobar'.
    if not (args.mirror and args.mirror_prefix and _path_is_under(args.scope, args.mirror_prefix)):
        return None
    scope_rel = args.scope[len(args.mirror_prefix):].lstrip("/\\") if len(args.scope) > len(args.mirror_prefix) else ""
    root = Path(args.mirror) / scope_rel if scope_rel else Path(args.mirror)
    if not root.is_dir():
        # Mirror claims to cover the scope but the directory isn't there — user
        # probably has a stale mirror.
        _log(
            f"Warning: mirror covers '{args.scope}' by prefix but '{root}' is not a directory; "
            "falling back to REST. (Stale mirror?)"
        )
        return None

    def folder_failed(error):
        _log(f"Error: could not list mirror folder: {error}")
        progress.unreadable += 1

    prefix_clean = args.mirror_prefix.rstrip("/\\")
    files = {}
    for dirpath, _dirs, names in os.walk(root, onerror=folder_failed):
        for name in names:
            if args.file_glob and not fnmatch(name, args.file_glob):
                continue
            file = Path(dirpath) / name
            files[f"{prefix_clean}/{file.relative_to(args.mirror).as_posix()}"] = file
    _log(f"Searching {len(files)} files in the local mirror ...")
    return files, lambda path: _read_local(files[path])


def _rest_source(args, cache, progress):
    """Return (TFVC paths, load) for a scope listed over REST.

    Each file comes from the mirror when it has a readable copy, then from the cache when it
    hasn't changed since, and is downloaded otherwise.
    A file that can't be read loads as None — partial results beat total failure."""
    _log(f"Listing files under {args.scope} ...")
    items = tfvc_items_list(args.org, args.project, args.scope, "Full")
    versions = {
        x["path"]: x.get("version") for x in items
        if x.get("path") and not x.get("isFolder")
        and (not args.file_glob or fnmatch(Path(x["path"]).name, args.file_glob))
    }
    local_files = {x: mirror_lookup(args.mirror, args.mirror_prefix, x) for x in versions}
    if not args.no_cache:
        cache.open()
        cache.forget_missing(args.scope, (x["path"] for x in items if x.get("path")))
    cached = sum(local_files[x] is None and cache.has(x, version) for x, version in versions.items())
    downloads = sum(x is None for x in local_files.values()) - cached
    if downloads > args.max_files:
        sys.exit(
            f"Error: this search would download {downloads} files, over the limit of {args.max_files}. "
            "Nothing was searched.\n"
            "Hint: narrow --scope or --file-glob, or search one subfolder at a time."
        )
    from_cache = f", {cached} unchanged in the cache" if cache.is_open else ""
    _log(f"Searching {len(versions)} files ({downloads} to download{from_cache}), {args.workers} at a time ...")
    progress.downloads = downloads
    download_numbers = itertools.count(1)

    def load(path):
        content = _read_local(local_files[path]) if local_files[path] else None
        if content is None:
            content = cache.get(path, versions[path])
        if content is not None:
            return content
        # A mirror or cache that fails partway can cause more downloads than were counted.
        if next(download_numbers) > args.max_files:
            _end_search(_gate, (
                f"Error: the search stopped at the limit of {args.max_files} downloads, because files "
                "in the mirror or the cache could not be read."
            ))
        content = tfvc_item_content(args.org, args.project, path, fatal=False)
        progress.count_download()
        if content is not None:
            cache.put(path, versions[path], content)
        return content

    return versions, load


class _Progress:
    """Reports a running search on stderr every PROGRESS_INTERVAL_SECONDS.

    It reports from its own thread, so the lines keep coming during the listing, a slow
    download or a pause."""

    def __init__(self):
        self.total = None
        # Files to download, or None for a search of local files only.
        self.downloads = None
        self.downloaded = 0
        self._lock = threading.Lock()
        self.done = 0
        self.searched = 0
        self.matches = 0
        self.unreadable = 0
        self._start = time.monotonic()
        self._search_start = self._start
        self._stopped = threading.Event()
        self._thread = threading.Thread(target=self._report_until_stopped, daemon=True)

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, *_exc):
        self._stopped.set()
        self._thread.join()

    def start_search(self, total):
        self._search_start = time.monotonic()
        self.total = total

    def count_download(self):
        with self._lock:
            self.downloaded += 1

    def record(self, match_count):
        """Count one finished file. `match_count` is None if it could not be read."""
        self.done += 1
        if match_count is None:
            self.unreadable += 1
        else:
            self.searched += 1
            self.matches += match_count

    def status(self):
        elapsed = time.monotonic() - self._start
        if self.total is None:
            return f"Progress: still listing files, {elapsed:.0f}s elapsed"
        done = self.done
        # Cached files take almost no time, so the estimate follows the downloads.
        finished, planned = (done, self.total) if self.downloads is None else (self.downloaded, self.downloads)
        per_file = (time.monotonic() - self._search_start) / finished if finished else 0
        left = f", about {per_file * (planned - finished):.0f}s left" if 0 < finished <= planned else ""
        unreadable = f", {self.unreadable} unreadable" if self.unreadable else ""
        return (
            f"Progress: {done}/{self.total} files, {self.matches} matching lines{unreadable}, "
            f"{elapsed:.0f}s elapsed{left}"
        )

    def finish(self):
        elapsed = time.monotonic() - self._start
        _log(f"Done: {self.searched} files, {self.matches} matching lines, {elapsed:.0f}s")
        if self.unreadable:
            _log(f"Warning: {self.unreadable} files or folders could not be read, so these results are incomplete")

    def _report_until_stopped(self):
        while not self._stopped.wait(PROGRESS_INTERVAL_SECONDS):
            _log(self.status())


def _load_in_order(paths, load, workers):
    """Yield (path, load(path)) in the order of `paths`, loading up to `workers` at once.

    Only a few files per worker are queued, so a large scope is never all in memory."""
    remaining = iter(paths)
    pending = deque()
    executor = ThreadPoolExecutor(max_workers=workers)
    try:
        while True:
            while len(pending) < workers * QUEUED_FILES_PER_WORKER:
                path = next(remaining, None)
                if path is None:
                    break
                pending.append((path, executor.submit(load, path)))
            if not pending:
                return
            path, future = pending.popleft()
            _wait_for(future)
            yield path, future.result()
    finally:
        executor.shutdown(wait=False, cancel_futures=True)


def _emit_matches(path, content, pattern):
    """Print each matching line and return how many there were. Flushes, so that matches
    reach a pipe or file as they are found instead of when the search ends."""
    count = 0
    for i, line in enumerate(content.splitlines(), start=1):
        if pattern.search(line):
            print(f"{path}:{i}:{line}")
            count += 1
    if count:
        sys.stdout.flush()
    return count


def cmd_changeset(args):
    url = (
        _tfvc_changeset_url(args.org, args.id)
        + "?"
        + urllib.parse.urlencode({"includeDetails": "true", "api-version": DEFAULT_API_VERSION})
    )
    data = json.loads(_ado_request(url, "application/json").decode("utf-8"))
    author_obj = data.get("author") or {}
    author = author_obj.get("displayName") or author_obj.get("name", "")
    date = data.get("createdDate", "")
    comment = re.sub(r"[\r\n\t]+", " ", data.get("comment") or "")
    print(f"{args.id}\t{author}\t{date}\t{comment}")


def cmd_changeset_files(args):
    url = (
        _tfvc_changeset_url(args.org, args.id)
        + f"/changes?$top=5000&api-version={DEFAULT_API_VERSION}"
    )
    data = json.loads(_ado_request(url, "application/json").decode("utf-8"))
    reported = data.get("count", 0)
    items = data.get("value", [])
    if reported > len(items):
        print(
            f"warning: changeset {args.id} has {reported} changes but only {len(items)} were returned"
            " — results truncated by ADO server-side pagination cap",
            file=sys.stderr,
        )
    for change in items:
        change_type = change.get("changeType", "")
        path = (change.get("item") or {}).get("path", "")
        print(f"{change_type}\t{path}")


def _worker_count(value):
    if not (value.isdecimal() and 1 <= int(value) <= MAX_WORKERS):
        raise argparse.ArgumentTypeError(f"must be a number from 1 to {MAX_WORKERS}")
    return int(value)


def _file_limit(value):
    if not value.isdecimal():
        raise argparse.ArgumentTypeError("must be 0 or more")
    return int(value)


def build_parser():
    parser = argparse.ArgumentParser(
        prog="tfvc-search",
        description="Search and read Azure DevOps TFVC content without a local workspace.",
        epilog=(
            "Local mirror (much faster): add a `## TFVC Mirror` block to "
            "~/.claude/CLAUDE.md with `Mirror path:` and `Mirror prefix:` lines, "
            "and the /tfvc-search skill picks them up automatically. "
            "See the plugin README for the exact format."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    def add_common(p, *, need_scope):
        p.add_argument("--org", required=True, help="ADO organization name (e.g. 'myorg') or full URL")
        p.add_argument("--project", required=True, help="ADO project name")
        if need_scope:
            p.add_argument("--scope", required=True, help="TFVC scope path (e.g. '$/Foo/Bar')")
        p.add_argument("--mirror", help="Optional local directory mirroring a TFVC subtree; prefer over REST when the file/scope is present")
        p.add_argument("--mirror-prefix", help="TFVC path that the mirror's root maps to (required with --mirror)")

    p_grep = sub.add_parser("grep", help="Recursive regex search under a TFVC scope")
    add_common(p_grep, need_scope=True)
    p_grep.add_argument("--pattern", required=True, help="Python regex to search for")
    p_grep.add_argument("--file-glob", help="Filter filenames by glob (e.g. '*.sql')")
    p_grep.add_argument("--workers", type=_worker_count, default=DEFAULT_WORKERS, help=f"Files to fetch at once over REST, 1-{MAX_WORKERS} (default: %(default)s)")
    p_grep.add_argument("--max-files", type=_file_limit, default=DEFAULT_MAX_FILES, help="Stop before searching if more files than this must be downloaded (default: %(default)s)")
    p_grep.add_argument("--no-cache", action="store_true", help="Download every file, and neither read nor write the local cache")
    p_grep.set_defaults(func=cmd_grep)

    p_read = sub.add_parser("read", help="Read content of a single TFVC item")
    add_common(p_read, need_scope=False)
    p_read.add_argument("--path", required=True, help="TFVC item path (e.g. '$/Foo/Bar/File.sql')")
    p_read.set_defaults(func=cmd_read)

    p_ls = sub.add_parser("ls", help="List items under a TFVC path")
    add_common(p_ls, need_scope=True)
    p_ls.add_argument("--recursive", action="store_true", help="Recurse into subfolders")
    p_ls.set_defaults(func=cmd_ls)

    def add_changeset_args(p):
        p.add_argument("--org", required=True, help="ADO organization name or full URL")
        p.add_argument("--project", required=True, help="ADO project name (accepted for consistency; changeset endpoints are org-scoped)")
        p.add_argument("--id", required=True, type=int, help="Changeset ID (e.g. 1234)")

    p_cs = sub.add_parser("changeset", help="Show metadata for a TFVC changeset")
    add_changeset_args(p_cs)
    p_cs.set_defaults(func=cmd_changeset)

    p_csf = sub.add_parser("changeset-files", help="List files changed in a TFVC changeset")
    add_changeset_args(p_csf)
    p_csf.set_defaults(func=cmd_changeset_files)

    p_clear = sub.add_parser("clear-cache", help="Delete the file contents that grep has cached on this machine")
    p_clear.set_defaults(func=cmd_clear_cache)

    return parser


def _check_msys_mangle(value, flag_name):
    """Detect MSYS/Git-Bash path mangling of TFVC '$/...' args.

    Two mangling shapes:

    1. '$/Foo' with the `$` surviving: MSYS rewrites to '$<drive>:<mount>/Foo'
       (first char `$`, second is drive letter).
    2. '$/Foo' unquoted in bash: `$` is consumed as an undefined variable expansion
       (empty), leaving `/Foo`, which MSYS then rewrites to '<drive>:<mount>/Foo'
       (first char drive letter — no `$` at all).

    Neither is a valid TFVC path (they must start with '$/'), so any arg on a
    TFVC-path flag starting with '[$]?<drive>:[/\\]' is safe to reject.
    """
    if re.match(r"^\$?[A-Za-z]:[\\/]", value):
        sys.exit(
            f"Error: {flag_name} looks MSYS/Git-Bash-mangled: {value!r}\n"
            "TFVC paths must start with '$/' but the arg was rewritten to a Windows-style "
            "path before Python received it.\n"
            "Fix: use single-quotes around the path AND prefix the command with "
            "MSYS_NO_PATHCONV=1. Example:\n"
            "  MSYS_NO_PATHCONV=1 python <script> <subcommand> --scope '$/Foo/Bar' ..."
        )


def _normalize_org(org):
    """Extract the ADO organization name from a bare name or full URL.

    Handles:
      - 'myorg'                               → 'myorg'
      - 'https://dev.azure.com/myorg'         → 'myorg'
      - 'https://dev.azure.com/myorg/'        → 'myorg'
      - 'https://dev.azure.com/myorg/project' → 'myorg' (first path segment, NOT last)
      - 'https://myorg.visualstudio.com/'     → 'myorg' (legacy ADO URL form)
    """
    if not org.startswith(("http://", "https://")):
        return org
    parsed = urllib.parse.urlparse(org)
    host = parsed.netloc.lower()
    if host in ("dev.azure.com", "www.dev.azure.com"):
        parts = [p for p in parsed.path.split("/") if p]
        if parts:
            return parts[0]
    elif host.endswith(".visualstudio.com"):
        return host[: -len(".visualstudio.com")]
    # Unrecognized URL shape — leave as-is; the REST call will 404 and surface the mistake.
    return org


def main(argv=None):
    global _gate
    _gate = RequestGate()
    parser = build_parser()
    args = parser.parse_args(argv)

    # MSYS detection runs FIRST so users with a mangled --mirror-prefix see the
    # specific MSYS hint rather than the generic "must be given together" error.
    for attr in ("scope", "path", "mirror_prefix"):
        val = getattr(args, attr, None)
        if val:
            _check_msys_mangle(val, f"--{attr.replace('_', '-')}")

    if bool(getattr(args, "mirror", None)) != bool(getattr(args, "mirror_prefix", None)):
        parser.error("--mirror and --mirror-prefix must be given together")

    if getattr(args, "mirror", None):
        args.mirror = args.mirror.rstrip("/\\")

    if getattr(args, "org", None):
        args.org = _normalize_org(args.org)

    args.func(args)


def run_process():
    """Run main() and end the process at once.

    A normal exit waits for every worker, so an error could be followed by a minute of
    silence while downloads in progress, or a hung `az`, finish."""
    # A piped stdout on Windows uses the system code page, and one character outside it
    # would end the whole search with a UnicodeEncodeError. It also turns \n into \r\n.
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace", newline="\n")
    code = 1
    try:
        main()
        sys.stdout.flush()
        code = 0
    except SystemExit as e:
        if isinstance(e.code, str):
            _log(e.code)
        else:
            code = e.code or 0
    except KeyboardInterrupt:
        _log("Stopped by the user")
        code = 130
    except OSError as e:
        # `| head` closes the pipe early. Windows reports that as EINVAL.
        if e.errno not in (errno.EPIPE, errno.EINVAL):
            traceback.print_exc()
        else:
            _log("Stopped: the program reading the output closed it")
    except Exception:
        traceback.print_exc()
    try:
        sys.stdout.flush()
    except OSError:
        pass
    os._exit(code)


if __name__ == "__main__":
    if sys.version_info < (3, 9):
        sys.exit("Error: tfvc-search needs Python 3.9 or later.")
    run_process()
