#!/usr/bin/env python3
"""Smoke tests for tfvc-search.py — run via `python test_tfvc-search.py`.

Mocks `az` (token fetch) and `urllib.request.urlopen` (REST calls). No network required:
the tests that start a real process use a local mirror or a fake `az`.
"""

import importlib.util
import errno
import http.client
import io
import json
import os
import shutil
import socket
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest import mock


def _load_module():
    # Filename has a hyphen, so import via spec rather than `import tfvc_search`.
    here = Path(__file__).resolve().parent
    spec = importlib.util.spec_from_file_location("tfvc_search", here / "tfvc-search.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tfvc = _load_module()
SCRIPT = Path(__file__).resolve().parent / "tfvc-search.py"


def setUpModule():
    # The tests must not depend on an installed Azure CLI.
    which = mock.patch("shutil.which", return_value="az")
    which.start()
    unittest.addModuleCleanup(which.stop)
    # Keep every test away from the developer's real cache.
    folder = tempfile.TemporaryDirectory()
    unittest.addModuleCleanup(folder.cleanup)
    environment = mock.patch.dict(os.environ, {"TFVC_SEARCH_CACHE_DIR": folder.name})
    environment.start()
    unittest.addModuleCleanup(environment.stop)


def _fake_token_subprocess():
    result = mock.Mock()
    result.stdout = "FAKE_TOKEN\n"
    result.returncode = 0
    return result


def _http_response(body_bytes, *, status=200, headers=None, url="https://dev.azure.com/o/p/_apis/tfvc/items"):
    resp = mock.MagicMock()
    resp.__enter__.return_value = resp
    resp.read.return_value = body_bytes
    resp.status = status
    resp.headers = headers or {}
    resp.geturl.return_value = url
    return resp


def _http_error(code=500, reason="Server Error", body=b""):
    return urllib.error.HTTPError(
        url="https://example.com",
        code=code,
        msg=reason,
        hdrs={},
        fp=io.BytesIO(body),
    )


class CommandFileTests(unittest.TestCase):
    """The command file is what an agent follows, so its invocation is part of the behavior."""

    TEXT = (SCRIPT.parents[1] / "commands" / "tfvc-search.md").read_text(encoding="utf-8")

    def test_command_runs_the_script_of_its_own_plugin_copy(self):
        # Arrange
        own_script = "python '${CLAUDE_PLUGIN_ROOT}/scripts/tfvc-search.py' "
        # Act
        commands = [x for x in self.TEXT.splitlines() if x.startswith("MSYS_NO_PATHCONV=1 python ")]
        # Assert
        self.assertTrue(commands)
        for command in commands:
            self.assertIn(own_script, command)

    def test_command_does_not_search_for_a_script(self):
        # Assert: a search can find an old version that is still on disk.
        self.assertNotIn("find ~", self.TEXT)

    def test_command_runs_in_the_users_conversation(self):
        # Act
        frontmatter = self.TEXT.split("---")[1]
        # Assert: a fork hides progress, and a model setting would apply to the whole turn.
        self.assertNotIn("context:", frontmatter)
        self.assertNotIn("model:", frontmatter)


class CliValidationTests(unittest.TestCase):
    # argparse writes validation errors to stderr and exits with code 2. Assertions
    # check stderr content (not just "any SystemExit") so a regression where the
    # exit happens for an unrelated reason (e.g., az-not-found) would fail the test.

    def test_no_subcommand_errors(self):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err, self.assertRaises(SystemExit):
            tfvc.main([])
        self.assertIn("required", err.getvalue().lower())

    def test_grep_requires_pattern(self):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err, self.assertRaises(SystemExit):
            tfvc.main(["grep", "--org", "o", "--project", "p", "--scope", "$/S"])
        self.assertIn("--pattern", err.getvalue())

    def test_mirror_without_prefix_errors(self):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err, self.assertRaises(SystemExit):
            tfvc.main([
                "read", "--org", "o", "--project", "p",
                "--path", "$/S/F.sql", "--mirror", "/tmp/m",
            ])
        self.assertIn("--mirror and --mirror-prefix", err.getvalue())

    def test_mirror_prefix_without_mirror_errors(self):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err, self.assertRaises(SystemExit):
            tfvc.main([
                "read", "--org", "o", "--project", "p",
                "--path", "$/S/F.sql", "--mirror-prefix", "$/S",
            ])
        self.assertIn("--mirror and --mirror-prefix", err.getvalue())


class MsysMangleTests(unittest.TestCase):
    """_check_msys_mangle rejects both mangled shapes and runs before other validation."""

    def test_dollar_preserved_form_is_rejected(self):
        # Form 1: bash preserved '$', MSYS rewrote to '$C:/...'.
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$C:/Program Files/Git/Foo"])
        self.assertIn("MSYS_NO_PATHCONV=1", str(cm.exception))

    def test_dollar_stripped_form_is_rejected(self):
        # Form 2: bash ate '$' as undefined variable (empty), leaving '/Foo',
        # which MSYS then rewrote to 'C:/Program Files/Git/Foo' (no '$').
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "C:/Program Files/Git/Foo/Bar"])
        self.assertIn("MSYS_NO_PATHCONV=1", str(cm.exception))

    def test_path_flag_is_checked(self):
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["read", "--org", "o", "--project", "p", "--path", "$C:/Program Files/Git/Foo/F.sql"])
        self.assertIn("--path", str(cm.exception))

    def test_mirror_prefix_flag_is_checked(self):
        # --mirror-prefix is the third TFVC-path flag; make sure the check loop hits it too.
        with self.assertRaises(SystemExit) as cm:
            tfvc.main([
                "ls", "--org", "o", "--project", "p", "--scope", "$/S",
                "--mirror", "/tmp/m", "--mirror-prefix", "$C:/mangled",
            ])
        self.assertIn("--mirror-prefix", str(cm.exception))

    def test_valid_tfvc_path_passes_through(self):
        # Negative: a correctly-formed '$/Foo/Bar' must NOT trigger the check.
        # We mock the backends so the call goes through to a successful ls.
        with mock.patch("subprocess.run") as run, mock.patch("urllib.request.urlopen") as urlopen:
            run.return_value = _fake_token_subprocess()
            urlopen.return_value = _http_response(b'{"value":[]}')
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/Foo/Bar"])
            urlopen.assert_called_once()

    def test_msys_check_runs_before_mirror_symmetry_check(self):
        # If the user passes a mangled --mirror-prefix AND forgets --mirror, they should
        # see the specific MSYS hint rather than the generic "must be given together" error.
        with self.assertRaises(SystemExit) as cm:
            tfvc.main([
                "ls", "--org", "o", "--project", "p", "--scope", "$/S",
                "--mirror-prefix", "$C:/mangled",
            ])
        # Expect MSYS message, not the symmetry message.
        msg = str(cm.exception)
        self.assertIn("MSYS_NO_PATHCONV=1", msg)
        self.assertNotIn("must be given together", msg)


class OrgNormalizationTests(unittest.TestCase):
    """_normalize_org extracts the org from bare names, modern URLs, and legacy URLs."""

    def test_bare_org_unchanged(self):
        self.assertEqual(tfvc._normalize_org("myorg"), "myorg")

    def test_modern_url_single_path(self):
        self.assertEqual(tfvc._normalize_org("https://dev.azure.com/myorg"), "myorg")

    def test_modern_url_trailing_slash(self):
        self.assertEqual(tfvc._normalize_org("https://dev.azure.com/myorg/"), "myorg")

    def test_modern_url_with_project_takes_first_segment(self):
        # Critical regression: a user pasting a full browser URL would previously have
        # been silently normalized to 'myproject'. Now it's correctly 'myorg'.
        self.assertEqual(
            tfvc._normalize_org("https://dev.azure.com/myorg/myproject"),
            "myorg",
        )

    def test_modern_url_with_deep_path(self):
        self.assertEqual(
            tfvc._normalize_org("https://dev.azure.com/myorg/myproject/_git/repo"),
            "myorg",
        )

    def test_legacy_visualstudio_com_url(self):
        self.assertEqual(
            tfvc._normalize_org("https://myorg.visualstudio.com/"),
            "myorg",
        )

    def test_legacy_visualstudio_com_url_with_path(self):
        self.assertEqual(
            tfvc._normalize_org("https://myorg.visualstudio.com/myproject/_apis/tfvc"),
            "myorg",
        )

    def test_http_not_https(self):
        self.assertEqual(tfvc._normalize_org("http://dev.azure.com/myorg/"), "myorg")

    def test_unknown_url_shape_passes_through(self):
        # If we don't recognize the host, leave as-is — the REST call will surface the mistake.
        weird = "https://example.com/something"
        self.assertEqual(tfvc._normalize_org(weird), weird)


class PathIsUnderTests(unittest.TestCase):
    def test_exact_equality(self):
        self.assertTrue(tfvc._path_is_under("$/Foo/Bar", "$/Foo/Bar"))

    def test_descendant(self):
        self.assertTrue(tfvc._path_is_under("$/Foo/Bar/baz.sql", "$/Foo/Bar"))

    def test_string_prefix_but_not_path_prefix_rejected(self):
        # The critical bug fix: '$/Foobar' is a string prefix of '$/Foo' but NOT a path descendant.
        self.assertFalse(tfvc._path_is_under("$/Foobar", "$/Foo"))
        self.assertFalse(tfvc._path_is_under("$/Foobar/file.sql", "$/Foo"))

    def test_case_insensitive_equality(self):
        # TFVC is case-insensitive on Windows-backed ADO.
        self.assertTrue(tfvc._path_is_under("$/FOO/BAR", "$/foo/bar"))

    def test_case_insensitive_descendant(self):
        self.assertTrue(tfvc._path_is_under("$/foo/BAR/File.sql", "$/FOO/bar"))

    def test_trailing_slash_tolerance(self):
        self.assertTrue(tfvc._path_is_under("$/Foo/", "$/Foo"))
        self.assertTrue(tfvc._path_is_under("$/Foo", "$/Foo/"))

    def test_unrelated_paths(self):
        self.assertFalse(tfvc._path_is_under("$/Bar/baz.sql", "$/Foo"))


class DecodeContentTests(unittest.TestCase):
    def test_utf8(self):
        self.assertEqual(tfvc._decode_content(b"hello"), "hello")

    def test_utf8_bom_stripped(self):
        # UTF-8 BOM must be stripped so line-anchored regex (e.g. `^CREATE`) matches line 1.
        self.assertEqual(tfvc._decode_content(b"\xef\xbb\xbfCREATE PROC Foo\n"), "CREATE PROC Foo\n")

    def test_utf16_le_bom(self):
        self.assertEqual(tfvc._decode_content(b"\xff\xfeh\x00i\x00"), "hi")

    def test_utf16_be_bom(self):
        self.assertEqual(tfvc._decode_content(b"\xfe\xff\x00h\x00i"), "hi")

    def test_invalid_utf8_falls_back_to_replace(self):
        out = tfvc._decode_content(b"abc\x80\x81xyz")  # invalid UTF-8, no BOM at start
        self.assertIn("abc", out)
        self.assertIn("xyz", out)


class MirrorLookupTests(unittest.TestCase):
    def test_miss_when_mirror_not_set(self):
        self.assertIsNone(tfvc.mirror_lookup(None, None, "$/S/F.sql"))

    def test_miss_when_path_outside_prefix(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(tfvc.mirror_lookup(d, "$/OTHER", "$/S/F.sql"))

    def test_hit_when_file_exists(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "sub" / "F.sql"
            p.parent.mkdir(parents=True)
            p.write_text("contents")
            got = tfvc.mirror_lookup(d, "$/S", "$/S/sub/F.sql")
            self.assertEqual(got, p)

    def test_miss_when_file_absent(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(tfvc.mirror_lookup(d, "$/S", "$/S/absent.sql"))

    def test_case_insensitive_match(self):
        # Mirror prefix in one case, TFVC path in another — should still hit.
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "sub" / "F.sql"
            p.parent.mkdir(parents=True)
            p.write_text("contents")
            got = tfvc.mirror_lookup(d, "$/s", "$/S/sub/F.sql")
            self.assertEqual(got, p)

    def test_string_prefix_boundary_mismatch_rejected(self):
        # '$/Foobar' is a string prefix of '$/Foo' but should not resolve to the mirror.
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "bar" / "F.sql").parent.mkdir(parents=True)
            (Path(d) / "bar" / "F.sql").write_text("x")
            # If the old buggy logic stripped "$/Foo" from "$/Foobar/F.sql" it would
            # look for `d/bar/F.sql` and (coincidentally) find it. Case-boundary check
            # prevents that.
            self.assertIsNone(tfvc.mirror_lookup(d, "$/Foo", "$/Foobar/F.sql"))


class AuthTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("shutil.which", return_value=None)
    def test_missing_az_cli_exits_with_hint(self, _which):
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S"])
        self.assertIn("'az' CLI not found", str(cm.exception))

    @mock.patch("subprocess.run")
    def test_az_login_required_exits_with_hint(self, run):
        run.side_effect = subprocess.CalledProcessError(
            returncode=1, cmd=["az"], stderr="Please run 'az login' to setup account.\n",
        )
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S"])
        self.assertIn("az login", str(cm.exception))


class CmdLsTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_non_recursive_uses_onelevel(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({
            "value": [
                {"path": "$/S", "isFolder": True},
                {"path": "$/S/A.sql", "isFolder": False},
                {"path": "$/S/sub", "isFolder": True},
            ],
        }).encode())

        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S"])

        called_url = urlopen.call_args[0][0].full_url
        self.assertIn("recursionLevel=OneLevel", called_url)
        self.assertEqual(out.getvalue().strip().splitlines(), ["$/S/A.sql", "$/S/sub/"])

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_recursive_uses_full(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b'{"value":[]}')
        tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S", "--recursive"])
        self.assertIn("recursionLevel=Full", urlopen.call_args[0][0].full_url)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_scope_with_trailing_slash_is_filtered(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({
            "value": [
                {"path": "$/S/", "isFolder": True},
                {"path": "$/S/A.sql", "isFolder": False},
            ],
        }).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S"])
        self.assertEqual(out.getvalue().strip().splitlines(), ["$/S/A.sql"])

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_scope_filter_is_case_insensitive(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({
            "value": [
                {"path": "$/FOO", "isFolder": True},
                {"path": "$/FOO/A.sql", "isFolder": False},
            ],
        }).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/foo"])
        self.assertEqual(out.getvalue().strip().splitlines(), ["$/FOO/A.sql"])


class CmdReadTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_rest_path(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b"SELECT 1;\n")
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["read", "--org", "o", "--project", "p", "--path", "$/S/F.sql"])
        self.assertEqual(out.getvalue(), "SELECT 1;\n")
        self.assertEqual(urlopen.call_args[0][0].headers.get("Accept"), "text/plain")

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_mirror_hit_skips_rest(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "F.sql").write_bytes(b"-- from mirror\n")
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                tfvc.main([
                    "read", "--org", "o", "--project", "p",
                    "--path", "$/S/F.sql",
                    "--mirror", d, "--mirror-prefix", "$/S",
                ])
            self.assertEqual(out.getvalue(), "-- from mirror\n")
            urlopen.assert_not_called()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_mirror_miss_falls_back_to_rest(self, urlopen, run):
        # With --mirror set but the file not on disk, fall through to REST.
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b"from rest\n")
        with tempfile.TemporaryDirectory() as d:
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                tfvc.main([
                    "read", "--org", "o", "--project", "p",
                    "--path", "$/S/absent.sql",
                    "--mirror", d, "--mirror-prefix", "$/S",
                ])
            self.assertEqual(out.getvalue(), "from rest\n")
            urlopen.assert_called_once()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_http_404_exits_fatally(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.side_effect = _http_error(code=404, reason="Not Found", body=b'{"message":"not found"}')
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["read", "--org", "o", "--project", "p", "--path", "$/S/missing.sql"])
        msg = str(cm.exception)
        self.assertIn("404", msg)
        self.assertIn("Not Found", msg)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_url_error_exits_with_network_hint(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.side_effect = urllib.error.URLError("Connection timed out")
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["read", "--org", "o", "--project", "p", "--path", "$/S/F.sql"])
        self.assertIn("failed to reach server", str(cm.exception))

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_project_with_spaces_is_url_encoded(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b"")
        tfvc.main(["read", "--org", "o", "--project", "Contoso Databases", "--path", "$/S/F.sql"])
        called_url = urlopen.call_args[0][0].full_url
        self.assertIn("/Contoso%20Databases/", called_url)
        self.assertNotIn("Contoso Databases", called_url)


# Mock responses are handed out in call order, so these tests use one worker.
class CmdGrepTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_rest_emits_path_line_text(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        list_resp = _http_response(json.dumps({
            "value": [
                {"path": "$/S/a.sql", "isFolder": False},
                {"path": "$/S/b.txt", "isFolder": False},
            ],
        }).encode())
        a_body = _http_response(b"line one\nhas ColumnX here\nline three\n")
        b_body = _http_response(b"ColumnX also in b\n")
        urlopen.side_effect = [list_resp, a_body, b_body]

        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "ColumnX",
            ])

        self.assertEqual(out.getvalue().strip().splitlines(), [
            "$/S/a.sql:2:has ColumnX here",
            "$/S/b.txt:1:ColumnX also in b",
        ])

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_file_glob_narrows(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        list_resp = _http_response(json.dumps({
            "value": [
                {"path": "$/S/a.sql", "isFolder": False},
                {"path": "$/S/b.txt", "isFolder": False},
            ],
        }).encode())
        a_body = _http_response(b"ColumnX in a\n")
        urlopen.side_effect = [list_resp, a_body]

        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "ColumnX",
                "--file-glob", "*.sql",
            ])

        self.assertEqual(out.getvalue().strip(), "$/S/a.sql:1:ColumnX in a")
        self.assertEqual(urlopen.call_count, 2)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_mirror_covering_scope_skips_rest(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.sql").write_bytes(b"hit ColumnX\nother\n")
            (Path(d) / "nested").mkdir()
            (Path(d) / "nested" / "b.sql").write_bytes(b"also ColumnX\n")

            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                tfvc.main([
                    "grep", "--workers", "1", "--org", "o", "--project", "p",
                    "--scope", "$/S", "--pattern", "ColumnX",
                    "--mirror", d, "--mirror-prefix", "$/S",
                ])

            self.assertEqual(sorted(out.getvalue().strip().splitlines()), [
                "$/S/a.sql:1:hit ColumnX",
                "$/S/nested/b.sql:1:also ColumnX",
            ])
            urlopen.assert_not_called()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_fast_path_rejects_non_boundary_prefix_match(self, urlopen, run):
        # The regression: '$/Foobar' scope with '$/Foo' mirror prefix used to take the
        # fast path (string-startswith true) and walk $MIRROR looking for nonexistent
        # children, emitting nothing when it should have fallen through to REST.
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b'{"value":[]}')  # REST enumeration returns empty
        with tempfile.TemporaryDirectory() as d:
            # Put a file under the mirror that would've matched if the bug existed.
            (Path(d) / "F.sql").write_bytes(b"ColumnX\n")
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/Foobar", "--pattern", "ColumnX",
                "--mirror", d, "--mirror-prefix", "$/Foo",
            ])
            # If the fast path was (incorrectly) taken, urlopen would NOT be called.
            # The fix causes the fast path to be rejected → REST call happens.
            urlopen.assert_called_once()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_fast_path_case_insensitive(self, urlopen, run):
        # Mirror prefix and scope differ in case — fast path should still engage.
        run.return_value = _fake_token_subprocess()
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.sql").write_bytes(b"hit ColumnX\n")
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                tfvc.main([
                    "grep", "--workers", "1", "--org", "o", "--project", "p",
                    "--scope", "$/FOO", "--pattern", "ColumnX",
                    "--mirror", d, "--mirror-prefix", "$/foo",
                ])
            self.assertIn("ColumnX", out.getvalue())
            urlopen.assert_not_called()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_invalid_regex_exits_with_friendly_error(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        with self.assertRaises(SystemExit) as cm:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "(unclosed",
            ])
        self.assertIn("invalid regex", str(cm.exception))
        urlopen.assert_not_called()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_empty_scope_produces_no_output(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b'{"value":[]}')
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "anything",
            ])
        self.assertEqual(out.getvalue(), "")

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_per_file_http_error_is_logged_and_skipped(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        list_resp = _http_response(json.dumps({
            "value": [
                {"path": "$/S/a.sql", "isFolder": False},
                {"path": "$/S/b.sql", "isFolder": False},
            ],
        }).encode())
        a_error = _http_error(code=403, reason="Forbidden", body=b'{"message":"forbidden"}')
        b_body = _http_response(b"ColumnX is here\n")
        urlopen.side_effect = [list_resp, a_error, b_body]

        with mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO) as err, \
             self.assertRaises(SystemExit) as cm:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "ColumnX",
            ])

        self.assertEqual(out.getvalue().strip(), "$/S/b.sql:1:ColumnX is here")
        self.assertIn("403", err.getvalue())
        self.assertEqual(cm.exception.code, tfvc.EXIT_INCOMPLETE)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_list_call_failure_is_fatal(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        # Two responses only, so an endless refresh loop would fail here instead of hanging.
        urlopen.side_effect = [_http_error(code=401, reason="Unauthorized") for _ in range(2)]
        with self.assertRaises(SystemExit) as cm:
            tfvc.main([
                "grep", "--workers", "1", "--org", "o", "--project", "p",
                "--scope", "$/S", "--pattern", "anything",
            ])
        # Tighten: assert the error refers to the 401, not just any SystemExit.
        self.assertIn("401", str(cm.exception))

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_grep_local_honors_file_glob(self, urlopen, run):
        # Local fast-path + --file-glob: ensure the glob filter applies during os.walk.
        run.return_value = _fake_token_subprocess()
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.sql").write_bytes(b"ColumnX here\n")
            (Path(d) / "b.txt").write_bytes(b"ColumnX here too\n")
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                tfvc.main([
                    "grep", "--workers", "1", "--org", "o", "--project", "p",
                    "--scope", "$/S", "--pattern", "ColumnX",
                    "--file-glob", "*.sql",
                    "--mirror", d, "--mirror-prefix", "$/S",
                ])
            output = out.getvalue()
            self.assertIn("a.sql", output)
            self.assertNotIn("b.txt", output)
            urlopen.assert_not_called()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_fast_path_stale_mirror_falls_back_with_warning(self, urlopen, run):
        # Mirror prefix claims to cover scope but the target directory doesn't exist
        # on disk — should emit a stderr warning AND fall through to REST.
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b'{"value":[]}')
        with tempfile.TemporaryDirectory() as d:
            # Note: no `sub/` directory created.
            with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
                tfvc.main([
                    "grep", "--workers", "1", "--org", "o", "--project", "p",
                    "--scope", "$/S/sub", "--pattern", "anything",
                    "--mirror", d, "--mirror-prefix", "$/S",
                ])
            self.assertIn("Stale mirror", err.getvalue())
            urlopen.assert_called_once()


class TimeoutTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_urlopen_is_called_with_expected_timeout(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(b'{"value":[]}')
        tfvc.main(["ls", "--org", "o", "--project", "p", "--scope", "$/S"])
        _, kwargs = urlopen.call_args
        # Tighten: assert the actual configured value, not just "> 0".
        self.assertEqual(kwargs.get("timeout"), tfvc.DEFAULT_HTTP_TIMEOUT)


class CmdChangesetTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_happy_path_outputs_tab_separated_fields(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "changesetId": 1234,
            "author": {"displayName": "Alex Example"},
            "createdDate": "2026-01-15T09:30:00Z",
            "comment": "Add GetCustomerOrders function",
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "1234"])
        line = out.getvalue()
        self.assertIn("1234", line)
        self.assertIn("Alex Example", line)
        self.assertIn("2026-01-15T09:30:00Z", line)
        self.assertIn("Add GetCustomerOrders function", line)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_url_is_org_scoped_no_project(self, urlopen, run):
        # The changeset endpoint must NOT include the project in the URL — it is
        # org-scoped and returns 404 if the project segment is present.
        run.return_value = _fake_token_subprocess()
        payload = {"changesetId": 99, "author": {}, "createdDate": "", "comment": ""}
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        tfvc.main(["changeset", "--org", "myorg", "--project", "MyProject", "--id", "99"])
        called_url = urlopen.call_args[0][0].full_url
        self.assertIn("/myorg/_apis/tfvc/changesets/99", called_url)
        self.assertNotIn("MyProject", called_url)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_multiline_comment_flattened_to_single_line(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "changesetId": 1,
            "author": {"displayName": "A"},
            "createdDate": "2026-01-01T00:00:00Z",
            "comment": "line one\r\nline two\nline three",
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "1"])
        # Output must be a single line — no embedded newlines from the comment.
        lines = out.getvalue().splitlines()
        self.assertEqual(len(lines), 1)
        self.assertIn("line one", lines[0])
        self.assertIn("line two", lines[0])

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_missing_comment_does_not_crash(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {"changesetId": 1, "author": {"displayName": "A"}, "createdDate": "2026-01-01T00:00:00Z"}
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "1"])
        self.assertIn("1", out.getvalue())

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_author_falls_back_to_name_field(self, urlopen, run):
        # ADO sometimes returns 'name' instead of 'displayName'.
        run.return_value = _fake_token_subprocess()
        payload = {
            "changesetId": 2,
            "author": {"name": "fallback.user@example.com"},
            "createdDate": "2026-01-01T00:00:00Z",
            "comment": "",
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "2"])
        self.assertIn("fallback.user@example.com", out.getvalue())

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_tab_in_comment_replaced_with_space(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "changesetId": 1,
            "author": {"displayName": "A"},
            "createdDate": "2026-01-01T00:00:00Z",
            "comment": "part one\tpart two",
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "1"])
        line = out.getvalue()
        # Embedded tab must not appear — it would corrupt the tab-separated output format.
        self.assertNotIn("one\ttwo", line)
        self.assertIn("part one", line)
        self.assertIn("part two", line)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_bare_cr_in_comment_replaced_with_space(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "changesetId": 1,
            "author": {"displayName": "A"},
            "createdDate": "2026-01-01T00:00:00Z",
            "comment": "line one\rline two",
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "1"])
        lines = out.getvalue().splitlines()
        self.assertEqual(len(lines), 1)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_http_error_exits_fatally(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.side_effect = _http_error(code=404, reason="Not Found", body=b'{"message":"not found"}')
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["changeset", "--org", "o", "--project", "p", "--id", "9999"])
        self.assertIn("404", str(cm.exception))


class CmdChangesetFilesTests(unittest.TestCase):
    def setUp(self):
        tfvc.get_access_token.cache_clear()

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_happy_path_outputs_change_type_and_path(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "count": 2,
            "value": [
                {"changeType": "add, edit, encoding", "item": {"path": "$/S/new.sql"}},
                {"changeType": "edit", "item": {"path": "$/S/existing.sql"}},
            ],
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "1234"])
        lines = out.getvalue().strip().splitlines()
        self.assertEqual(len(lines), 2)
        self.assertIn("add, edit, encoding", lines[0])
        self.assertIn("$/S/new.sql", lines[0])
        self.assertIn("edit", lines[1])
        self.assertIn("$/S/existing.sql", lines[1])

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_url_is_org_scoped_no_project(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({"count": 0, "value": []}).encode())
        tfvc.main(["changeset-files", "--org", "myorg", "--project", "MyProject", "--id", "42"])
        called_url = urlopen.call_args[0][0].full_url
        self.assertIn("/myorg/_apis/tfvc/changesets/42/changes", called_url)
        self.assertNotIn("MyProject", called_url)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_url_includes_top_to_avoid_silent_truncation(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({"count": 0, "value": []}).encode())
        tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "1"])
        called_url = urlopen.call_args[0][0].full_url
        self.assertIn("$top=5000", called_url)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_truncation_warning_when_count_exceeds_returned_items(self, urlopen, run):
        # ADO may silently cap $top below the requested value; count > len(value) detects it.
        run.return_value = _fake_token_subprocess()
        payload = {
            "count": 150,
            "value": [{"changeType": "edit", "item": {"path": "$/S/file.sql"}}],
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
                tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "42"])
        warning = err.getvalue()
        self.assertIn("150", warning)
        self.assertIn("1", warning)
        self.assertIn("truncated", warning)

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_no_truncation_warning_when_count_matches(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        payload = {
            "count": 2,
            "value": [
                {"changeType": "edit", "item": {"path": "$/S/a.sql"}},
                {"changeType": "edit", "item": {"path": "$/S/b.sql"}},
            ],
        }
        urlopen.return_value = _http_response(json.dumps(payload).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
                tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "1"])
        self.assertEqual(err.getvalue(), "")

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_empty_changeset_produces_no_output(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.return_value = _http_response(json.dumps({"count": 0, "value": []}).encode())
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "1"])
        self.assertEqual(out.getvalue(), "")

    @mock.patch("subprocess.run")
    @mock.patch("urllib.request.urlopen")
    def test_http_error_exits_fatally(self, urlopen, run):
        run.return_value = _fake_token_subprocess()
        urlopen.side_effect = _http_error(code=404, reason="Not Found", body=b'{"message":"not found"}')
        with self.assertRaises(SystemExit) as cm:
            tfvc.main(["changeset-files", "--org", "o", "--project", "p", "--id", "9999"])
        self.assertIn("404", str(cm.exception))


class FakeClock:
    """Replaces the module's clock and waits, so tests of pauses take no time."""

    def __init__(self, test):
        self.now = 1000.0
        self.sleeps = []
        for patcher in (
            mock.patch.object(tfvc.time, "monotonic", lambda: self.now),
            mock.patch.object(tfvc.RequestGate, "sleep", lambda _gate, seconds: self._sleep(seconds)),
        ):
            patcher.start()
            test.addCleanup(patcher.stop)

    def _sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


class RequestTests(unittest.TestCase):
    URL = "https://dev.azure.com/o/p/_apis/tfvc/items"

    def setUp(self):
        tfvc.get_access_token.cache_clear()
        self.addCleanup(tfvc.get_access_token.cache_clear)
        self.az = self._patch("subprocess.run")
        self.urlopen = self._patch("urllib.request.urlopen")
        self.az.return_value = _fake_token_subprocess()
        self.clock = FakeClock(self)
        gate = mock.patch.object(tfvc, "_gate", tfvc.RequestGate())
        gate.start()
        self.addCleanup(gate.stop)

    def _patch(self, target):
        patcher = mock.patch(target)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def _request(self, *, fatal=False):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            result = tfvc._ado_request(self.URL, "text/plain", fatal=fatal)
        self.stderr = err.getvalue()
        return result

    def test_ado_request_throttled_waits_for_retry_after(self):
        # Arrange
        too_many_requests = 429
        retry_after = 7
        throttled = _http_error(code=too_many_requests, reason="Too Many Requests")
        throttled.headers = {"Retry-After": str(retry_after)}
        self.urlopen.side_effect = [throttled, _http_response(b"ok")]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")
        self.assertEqual(self.clock.sleeps, [retry_after])
        self.assertIn("asked for a pause: waiting 7s", self.stderr)

    def test_ado_request_success_with_retry_after_pauses_next_request(self):
        # Arrange
        retry_after = 5
        self.urlopen.side_effect = [
            _http_response(b"one", headers={"Retry-After": str(retry_after)}), _http_response(b"two"),
        ]
        # Act
        first = self._request()
        sleeps_after_first = list(self.clock.sleeps)
        second = self._request()
        # Assert
        self.assertEqual((first, second), (b"one", b"two"))
        self.assertEqual(sleeps_after_first, [])
        self.assertEqual(self.clock.sleeps, [retry_after])

    def test_ado_request_transient_failures_are_retried(self):
        # Arrange
        first_backoff = 1
        failures = {
            "502": lambda: _http_error(code=502),
            "503": lambda: _http_error(code=503),
            "504": lambda: _http_error(code=504),
            "timeout": lambda: TimeoutError("timed out"),
            "timeout before Python 3.10": lambda: socket.timeout("timed out"),
            "wrapped timeout": lambda: urllib.error.URLError(TimeoutError("timed out")),
            "reset": lambda: ConnectionResetError("reset"),
            "truncated body": lambda: http.client.IncompleteRead(b""),
            "dropped TLS": lambda: ssl.SSLEOFError(8, "EOF"),
            "wrapped dropped TLS": lambda: urllib.error.URLError(ssl.SSLEOFError(8, "EOF")),
            "DNS": lambda: urllib.error.URLError(socket.gaierror(11002, "try again")),
            "network unreachable": lambda: urllib.error.URLError(OSError(errno.ENETUNREACH, "unreachable")),
        }
        for name, failure in failures.items():
            with self.subTest(name):
                self.clock.sleeps.clear()
                self.urlopen.side_effect = [failure(), _http_response(b"ok")]
                # Act
                result = self._request()
                # Assert
                self.assertEqual(result, b"ok")
                self.assertEqual(self.clock.sleeps, [first_backoff])

    def test_ado_request_timeout_reading_body_is_retried(self):
        # Arrange
        stalled = _http_response(b"")
        stalled.read.side_effect = TimeoutError("timed out")
        self.urlopen.side_effect = [stalled, _http_response(b"ok")]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")

    def test_ado_request_error_body_unreadable_is_still_retried(self):
        # Arrange
        unavailable = 503
        failures = (TimeoutError("timed out"), ConnectionResetError("reset"), http.client.IncompleteRead(b""))
        for failure in failures:
            with self.subTest(type(failure).__name__):
                error = _http_error(code=unavailable)
                error.read = mock.Mock(side_effect=failure)
                self.urlopen.side_effect = [error, _http_response(b"ok")]
                # Act
                result = self._request()
                # Assert
                self.assertEqual(result, b"ok")

    def test_ado_request_error_body_unreadable_reports_original_error(self):
        # Arrange
        forbidden = 403
        error = _http_error(code=forbidden, reason="Forbidden")
        error.read = mock.Mock(side_effect=TimeoutError("timed out"))
        self.urlopen.side_effect = [error]
        # Act
        result = self._request()
        # Assert
        self.assertIsNone(result)
        self.assertIn("403 Forbidden", self.stderr)

    def test_ado_request_permanent_failures_are_not_retried(self):
        # Arrange
        failures = {
            "404": _http_error(code=404, reason="Not Found"),
            "500": _http_error(code=500),
            "certificate": urllib.error.URLError(ssl.SSLCertVerificationError("self-signed")),
            "unknown": urllib.error.URLError("unknown url type"),
        }
        for name, failure in failures.items():
            with self.subTest(name):
                self.urlopen.side_effect = [failure]
                # Act
                result = self._request()
                # Assert
                self.assertIsNone(result)
                self.assertEqual(self.clock.sleeps, [])

    def test_ado_request_repeated_timeout_gives_up(self):
        # Arrange
        backoffs = [1, 2]
        attempts = 3
        self.urlopen.side_effect = [TimeoutError("timed out")] * attempts
        # Act
        result = self._request()
        # Assert
        self.assertIsNone(result)
        self.assertEqual(self.clock.sleeps, backoffs)
        self.assertIn("Retrying after a failed request", self.stderr)

    def test_ado_request_fatal_repeated_failure_exits(self):
        # Arrange
        attempts = 3
        unavailable = 503
        self.urlopen.side_effect = [_http_error(code=unavailable) for _ in range(attempts)]
        # Act
        with self.assertRaises(SystemExit) as cm:
            self._request(fatal=True)
        # Assert
        self.assertIn(str(unavailable), str(cm.exception))

    def test_ado_request_expired_token_is_replaced_without_using_a_retry(self):
        # Arrange
        self.az.side_effect = [mock.Mock(stdout="OLD\n"), mock.Mock(stdout="NEW\n")]
        self.urlopen.side_effect = [
            _http_error(code=401), _http_error(code=503), _http_error(code=503), _http_response(b"ok"),
        ]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")
        self.assertEqual(self.urlopen.call_args[0][0].get_header("Authorization"), "Bearer NEW")

    def test_ado_request_one_stray_401_does_not_end_the_search(self):
        # Arrange: az returns the same token both times.
        unauthorized = 401
        self.urlopen.side_effect = [_http_error(code=unauthorized), _http_response(b"ok")]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")

    def test_ado_request_new_token_rejected_exits_even_when_not_fatal(self):
        # Arrange
        az_runs = 2
        self.az.side_effect = [mock.Mock(stdout="OLD\n"), mock.Mock(stdout="NEW\n")]
        self.urlopen.side_effect = [_http_error(code=401), _http_error(code=401)]
        # Act
        with self.assertRaises(SystemExit) as cm:
            self._request()
        # Assert
        self.assertIn("rejected the credentials twice (401", str(cm.exception))
        self.assertEqual(self.az.call_count, az_runs)

    def test_ado_request_sign_in_page_is_not_returned_as_content(self):
        # Arrange
        non_authoritative = 203
        pages = {
            "203": {"status": non_authoritative},
            "other host": {"url": "https://login.microsoftonline.com/x"},
            "sign-in path": {"url": "https://dev.azure.com/_signin?reply_to=x"},
        }
        for name, page in pages.items():
            with self.subTest(name):
                tfvc.get_access_token.cache_clear()
                self.az.side_effect = [mock.Mock(stdout="OLD\n"), mock.Mock(stdout="NEW\n")]
                self.urlopen.side_effect = [_http_response(b"<html>", **page), _http_response(b"ok")]
                # Act
                result = self._request()
                # Assert
                self.assertEqual(result, b"ok")

    def test_ado_request_page_from_another_host_twice_names_the_host(self):
        # Arrange
        page = {"url": "https://proxy.example.com/blocked"}
        self.urlopen.side_effect = [_http_response(b"<html>", **page), _http_response(b"<html>", **page)]
        # Act
        with self.assertRaises(SystemExit) as cm:
            self._request()
        # Assert
        self.assertIn("a page from proxy.example.com", str(cm.exception))

    def test_ado_request_legacy_host_is_content(self):
        # Arrange
        self.urlopen.side_effect = [_http_response(b"ok", url="https://o.visualstudio.com/p/_apis/tfvc/items")]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")

    def test_ado_request_asks_for_401_instead_of_sign_in_redirect(self):
        # Arrange
        self.urlopen.side_effect = [_http_response(b"ok")]
        # Act
        self._request()
        # Assert
        self.assertEqual(self.urlopen.call_args[0][0].get_header("X-tfs-fedauthredirect"), "Suppress")

    def test_discard_token_already_replaced_keeps_the_new_token(self):
        # Arrange
        self.az.return_value = mock.Mock(stdout="NEW\n")
        tfvc.get_access_token()
        # Act
        tfvc._discard_token("OLD")
        # Assert
        self.assertEqual(tfvc.get_access_token(), "NEW")
        self.az.assert_called_once()

    def test_discard_token_already_cleared_does_not_start_az(self):
        # Act
        tfvc._discard_token("OLD")
        # Assert
        self.az.assert_not_called()

    def test_current_token_parallel_workers_start_az_once(self):
        # Arrange
        workers = 8
        az_seconds = 0.05

        def slow_az(*_args, **_kwargs):
            time.sleep(az_seconds)
            return mock.Mock(stdout="T\n")

        self.az.side_effect = slow_az
        # Act
        with tfvc.ThreadPoolExecutor(workers) as pool:
            tokens = list(pool.map(lambda _: tfvc._current_token(tfvc._gate), range(workers)))
        # Assert
        self.assertEqual(tokens, ["T"] * workers)
        self.az.assert_called_once()

    def test_current_token_failing_az_is_started_once_for_all_workers(self):
        # Arrange: every worker is in line before `az` fails.
        workers = 8
        az_seconds = 0.05

        def failing_az(*_args, **_kwargs):
            time.sleep(az_seconds)
            raise subprocess.CalledProcessError(returncode=1, cmd=["az"], stderr="AADSTS700082")

        self.az.side_effect = failing_az

        def outcome(_):
            try:
                return tfvc._current_token(tfvc._gate)
            except (SystemExit, tfvc.SearchStopped) as e:
                return type(e)

        # Act
        with tfvc.ThreadPoolExecutor(workers) as pool:
            outcomes = list(pool.map(outcome, range(workers)))
        # Assert
        self.assertEqual(set(outcomes), {SystemExit, tfvc.SearchStopped})
        self.az.assert_called_once()
        self.assertIn("AADSTS700082", tfvc._gate.failure)

    def test_get_access_token_runs_az_checked_and_without_stdin(self):
        # Act
        tfvc.get_access_token()
        # Assert
        options = self.az.call_args[1]
        self.assertTrue(options["check"])
        self.assertEqual(options["stdin"], subprocess.DEVNULL)

    def test_ado_request_throttling_outlasts_ordinary_attempts(self):
        # Arrange
        throttled_times = 10
        too_many_requests = 429
        longest_backoff = 30
        self.urlopen.side_effect = [
            *(_http_error(code=too_many_requests) for _ in range(throttled_times)), _http_response(b"ok"),
        ]
        # Act
        result = self._request()
        # Assert
        self.assertEqual(result, b"ok")
        self.assertEqual(max(self.clock.sleeps), longest_backoff)

    def test_ado_request_endless_throttling_gives_up(self):
        # Arrange
        too_many_requests = 429
        most_attempts = 20
        self.urlopen.side_effect = lambda *_args, **_kwargs: self._raise(_http_error(code=too_many_requests))
        # Act
        result = self._request()
        # Assert
        self.assertIsNone(result)
        self.assertEqual(self.urlopen.call_count, most_attempts)
        self.assertIn(str(too_many_requests), self.stderr)

    def test_ado_request_retry_after_on_any_failure_pauses_all_workers(self):
        # Arrange: a 403 is not retried, but its pause still holds for the next request.
        forbidden = 403
        unavailable = 503
        retry_after = 9
        for code in (forbidden, unavailable):
            with self.subTest(code):
                self.clock.sleeps.clear()
                error = _http_error(code=code)
                error.headers = {"Retry-After": str(retry_after)}
                self.urlopen.side_effect = [error, _http_response(b"ok"), _http_response(b"ok")]
                # Act
                self._request()
                self._request()
                # Assert
                self.assertEqual(self.clock.sleeps, [retry_after])

    def test_ado_request_retry_after_date_uses_backoff(self):
        # Arrange
        first_backoff = 1
        error = _http_error(code=429)
        error.headers = {"Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"}
        self.urlopen.side_effect = [error, _http_response(b"ok")]
        # Act
        self._request()
        # Assert
        self.assertEqual(self.clock.sleeps, [first_backoff])

    def test_ado_request_many_failures_in_a_row_end_the_search(self):
        # Arrange
        allowed_failures = 9
        attempts = 3
        self.urlopen.side_effect = lambda *_args, **_kwargs: self._raise(
            urllib.error.URLError(socket.gaierror("no DNS")))
        for _ in range(allowed_failures):
            self.assertIsNone(self._request())
        # Act
        with self.assertRaises(SystemExit) as cm:
            self._request()
        # Assert
        self.assertIn("10 files in a row", str(cm.exception))
        self.assertEqual(self.urlopen.call_count, (allowed_failures + 1) * attempts)
        with self.assertRaises(tfvc.SearchStopped):
            self._request()

    def test_ado_request_answers_between_failures_keep_the_search_going(self):
        # Arrange: a missing file is an answer, so it also shows that the server is up.
        rounds = 4
        failures = 9
        attempts = 3
        not_found = 404
        answers = (lambda: _http_response(b"ok"), lambda: _http_error(code=not_found))
        for answer in answers:
            with self.subTest(answer):
                for _ in range(rounds):
                    # Act
                    self.urlopen.side_effect = [TimeoutError("timed out")] * failures * attempts + [answer()]
                    results = [self._request() for _ in range(failures + 1)]
                    # Assert
                    self.assertEqual(results[:failures], [None] * failures)

    def test_ado_request_many_missing_files_do_not_end_the_search(self):
        # Arrange
        files = 25
        not_found = 404
        self.urlopen.side_effect = [_http_error(code=not_found) for _ in range(files)]
        # Act
        results = [self._request() for _ in range(files)]
        # Assert
        self.assertEqual(results, [None] * files)

    def test_ado_request_does_not_send_the_token_after_a_redirect(self):
        # Arrange
        self.urlopen.side_effect = [_http_response(b"ok")]
        # Act
        self._request()
        # Assert: urllib copies `headers` to the redirected request, and leaves out the others.
        request = self.urlopen.call_args[0][0]
        self.assertNotIn("Authorization", request.headers)
        self.assertEqual(request.unredirected_hdrs["Authorization"], "Bearer FAKE_TOKEN")

    def test_ado_request_after_the_search_stopped_sends_nothing(self):
        # Arrange
        tfvc._gate.stop()
        # Act
        with self.assertRaises(tfvc.SearchStopped):
            self._request()
        # Assert
        self.urlopen.assert_not_called()

    def test_ado_request_error_keeps_url_and_server_response(self):
        # Arrange
        forbidden = 403
        self.urlopen.side_effect = [_http_error(code=forbidden, body=b"TF14098: Access Denied")]
        # Act
        self._request()
        # Assert
        self.assertIn(self.URL, self.stderr)
        self.assertIn("TF14098: Access Denied", self.stderr)

    @staticmethod
    def _raise(error):
        raise error


class HungAzTests(unittest.TestCase):
    def test_get_access_token_hung_az_exits(self):
        # Arrange: the fake `az` gives up by itself, so that a broken timeout fails this test.
        timeout = 0.05
        az_gives_up = 5
        finished = threading.Event()
        self.addCleanup(finished.set)
        tfvc.get_access_token.cache_clear()
        self.addCleanup(tfvc.get_access_token.cache_clear)
        # Act
        with mock.patch("subprocess.run", side_effect=lambda *_args, **_kwargs: finished.wait(az_gives_up)), \
             mock.patch.object(tfvc, "AZ_TIMEOUT_SECONDS", timeout), self.assertRaises(SystemExit) as cm:
            tfvc.get_access_token()
        # Assert
        self.assertIn("did not finish", str(cm.exception))


class RetryAfterTests(unittest.TestCase):
    def test_retry_after_number_is_kept_within_limits(self):
        # Arrange
        longest = tfvc.MAX_PAUSE_SECONDS
        cases = {"12": 12, "0": 0, "-5": 0, str(longest * 10): longest}
        for value, expected in cases.items():
            with self.subTest(value):
                # Act
                seconds = tfvc._retry_after({"Retry-After": value})
                # Assert
                self.assertEqual(seconds, expected)

    def test_retry_after_missing_or_date_is_zero(self):
        # Arrange
        none = 0
        for headers in (None, {}, {"Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"}):
            with self.subTest(headers):
                # Act
                seconds = tfvc._retry_after(headers)
                # Assert
                self.assertEqual(seconds, none)


class RequestGateTests(unittest.TestCase):
    def test_gate_stop_releases_a_waiting_worker(self):
        # Arrange
        long_pause = 300
        join_timeout = 10
        gate = tfvc.RequestGate()
        with mock.patch("sys.stderr", new_callable=io.StringIO):
            gate.pause(long_pause)
        released = threading.Event()

        def worker():
            try:
                gate.wait()
            except tfvc.SearchStopped:
                released.set()

        thread = threading.Thread(target=worker, daemon=True)
        thread.start()
        # Act
        gate.stop()
        # Assert
        self.assertTrue(released.wait(join_timeout))

    def _pause(self, gate, *pauses):
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            for seconds in pauses:
                gate.pause(seconds)
        return err.getvalue().splitlines()

    def test_gate_shorter_pause_does_not_cut_a_longer_one(self):
        # Arrange
        longer = 60
        shorter = 5
        clock = FakeClock(self)
        gate = tfvc.RequestGate()
        self._pause(gate, longer, shorter)
        # Act
        gate.wait()
        # Assert
        self.assertEqual(clock.sleeps, [longer])

    def test_gate_pause_extended_while_waiting_is_honored(self):
        # Arrange
        first = 5
        extension = 20
        clock = FakeClock(self)
        gate = tfvc.RequestGate()
        self._pause(gate, first)

        def extend(_gate, seconds):
            if not clock.sleeps:
                self._pause(gate, extension)
            clock._sleep(seconds)

        # Act
        with mock.patch.object(tfvc.RequestGate, "sleep", extend):
            gate.wait()
        # Assert
        self.assertEqual(sum(clock.sleeps), extension)

    def test_gate_pause_is_reported_once_unless_it_grows(self):
        # Arrange
        FakeClock(self)
        gate = tfvc.RequestGate()
        # Act
        lines = self._pause(gate, 5, 5, 5, 60, 0)
        # Assert
        self.assertEqual(lines, [
            "Azure DevOps asked for a pause: waiting 5s", "Azure DevOps asked for a pause: waiting 60s",
        ])

    def test_gate_stopped_refuses_new_requests(self):
        # Arrange
        gate = tfvc.RequestGate()
        gate.stop()
        # Act and assert
        with self.assertRaises(tfvc.SearchStopped):
            gate.wait()

    def test_gate_stop_keeps_the_first_failure(self):
        # Arrange
        gate = tfvc.RequestGate()
        # Act
        gate.stop("first")
        gate.stop("second")
        gate.stop()
        # Assert
        self.assertEqual(gate.failure, "first")

    def test_gate_note_retry_is_limited_across_workers(self):
        # Arrange
        clock = FakeClock(self)
        gate = tfvc.RequestGate()
        # Act
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            gate.note_retry("first")
            gate.note_retry("too soon")
            clock.now += tfvc.PROGRESS_INTERVAL_SECONDS
            gate.note_retry("second")
        # Assert
        self.assertEqual(err.getvalue().splitlines(), ["first", "second"])


class LoadInOrderTests(unittest.TestCase):
    def test_load_in_order_runs_in_parallel_and_keeps_order(self):
        # Arrange: every load waits for the others, so a serial version breaks the barrier.
        workers = 4
        barrier_timeout = 10
        barrier = threading.Barrier(workers, timeout=barrier_timeout)
        paths = ["d", "c", "b", "a"]

        def load(path):
            barrier.wait()
            return path.upper()

        # Act
        result = list(tfvc._load_in_order(paths, load, workers))
        # Assert
        self.assertEqual(result, [(x, x.upper()) for x in paths])

    def test_load_in_order_queues_only_a_few_files_per_worker(self):
        # Arrange
        workers = 2
        total = 1000
        taken = []

        def paths():
            for i in range(total):
                taken.append(i)
                yield str(i)

        results = tfvc._load_in_order(paths(), lambda x: x, workers)
        # Act
        next(results)
        # Assert
        self.assertEqual(len(taken), workers * tfvc.QUEUED_FILES_PER_WORKER)
        results.close()

    def test_load_in_order_error_in_load_is_raised_and_cancels_the_rest(self):
        # Arrange: the only worker stays busy until the rest should have been cancelled.
        workers = 1
        gives_up = 5
        blocked = threading.Event()
        second_done = threading.Event()
        loaded = []

        def load(path):
            loaded.append(path)
            if path == "bad":
                raise SystemExit("az failed")
            blocked.wait(gives_up)
            second_done.set()

        pools = []

        def pool(**kwargs):
            pools.append(ThreadPoolExecutor(**kwargs))
            return pools[0]

        # Act
        with mock.patch.object(tfvc, "ThreadPoolExecutor", pool), self.assertRaises(SystemExit):
            list(tfvc._load_in_order(["bad", "blocked", "queued"], load, workers))
        returned_before_the_worker = not second_done.is_set()
        blocked.set()
        pools[0].shutdown(wait=True)
        # Assert
        self.assertTrue(returned_before_the_worker)
        self.assertNotIn("queued", loaded)

    def test_load_in_order_waits_in_short_steps(self):
        # Arrange: Ctrl-C on Windows is handled only between waits.
        step = 0.01
        load_seconds = 0.1
        longest = []
        real_wait = tfvc.concurrent.futures.wait

        def wait(futures, timeout):
            longest.append(timeout)
            return real_wait(futures, timeout=timeout)

        # Act
        with mock.patch.object(tfvc, "WAIT_STEP_SECONDS", step), \
             mock.patch.object(tfvc.concurrent.futures, "wait", wait):
            list(tfvc._load_in_order(["a"], lambda _: time.sleep(load_seconds), 1))
        # Assert
        self.assertGreater(len(longest), 1)
        self.assertLessEqual(max(longest), step)


class ProgressTests(unittest.TestCase):
    def test_status_while_listing_says_so(self):
        # Arrange
        clock = FakeClock(self)
        progress = tfvc._Progress()
        clock.now += 25
        # Act
        status = progress.status()
        # Assert
        self.assertEqual(status, "Progress: still listing files, 25s elapsed")

    def test_status_before_first_file_has_no_estimate(self):
        # Arrange
        FakeClock(self)
        progress = tfvc._Progress()
        progress.start_search(4)
        # Act
        status = progress.status()
        # Assert
        self.assertEqual(status, "Progress: 0/4 files, 0 matching lines, 0s elapsed")

    def test_report_repeats_until_the_search_ends(self):
        # Arrange
        interval = 0.01
        wanted = 3
        deadline_seconds = 10
        lines = []
        enough = threading.Event()

        def log(line):
            lines.append(line)
            if len(lines) == wanted:
                enough.set()

        # Act
        with mock.patch.object(tfvc, "PROGRESS_INTERVAL_SECONDS", interval), mock.patch.object(tfvc, "_log", log):
            with tfvc._Progress() as progress:
                repeated = enough.wait(deadline_seconds)
            printed = len(lines)
            still_running = progress._thread.is_alive()
        # Assert
        self.assertTrue(repeated)
        self.assertFalse(still_running)
        self.assertEqual(len(lines), printed)

    def test_status_with_cached_files_estimates_from_downloads(self):
        # Arrange: 90 cached files are done at once, and 1 of 10 downloads took 30 seconds.
        elapsed = 30
        clock = FakeClock(self)
        progress = tfvc._Progress()
        progress.downloads = 10
        progress.start_search(100)
        for _ in range(91):
            progress.record(0)
        progress.count_download()
        clock.now += elapsed
        # Act
        status = progress.status()
        # Assert
        self.assertIn("91/100 files", status)
        self.assertIn("about 270s left", status)

    def test_status_estimates_time_left(self):
        # Arrange
        elapsed = 30
        matches = 2
        clock = FakeClock(self)
        progress = tfvc._Progress()
        listing = 100
        clock.now += listing
        progress.start_search(6)
        clock.now += elapsed
        progress.record(matches)
        progress.record(None)
        # Act
        status = progress.status()
        # Assert
        self.assertEqual(status, "Progress: 2/6 files, 2 matching lines, 1 unreadable, 130s elapsed, about 60s left")


class GrepReportTests(unittest.TestCase):
    """Runs grep with the listing and the downloads replaced."""

    def _grep(self, contents, *flags, extra_items=(), load=None):
        items = [{"path": x, "isFolder": False} for x in contents] + list(extra_items)
        self.exit_code = 0
        with mock.patch.object(tfvc, "tfvc_items_list", return_value=items), \
             mock.patch.object(
                 tfvc, "tfvc_item_content", side_effect=load or (lambda o, p, path, fatal: contents[path]),
             ) as self.download, \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            try:
                tfvc.main(["grep", "--org", "o", "--project", "p", "--scope", "$/S", "--pattern", "hit", *flags])
            except SystemExit as e:
                self.exit_code = e.code
        return out.getvalue(), err.getvalue()

    def test_grep_reports_listing_size_and_total_on_stderr(self):
        # Arrange
        contents = {"$/S/a.sql": "hit\nhit", "$/S/b.sql": "miss"}
        success = 0
        # Act
        out, err = self._grep(contents)
        # Assert
        self.assertEqual(out, "$/S/a.sql:1:hit\n$/S/a.sql:2:hit\n")
        self.assertIn("Listing files under $/S", err)
        self.assertIn("Searching 2 files", err)
        self.assertIn("Done: 2 files, 2 matching lines", err)
        self.assertNotIn("incomplete", err)
        self.assertEqual(self.exit_code, success)

    def test_grep_slow_file_reports_progress_while_waiting(self):
        # Arrange: the download ends only once a progress line has been printed.
        interval = 0.01
        deadline_seconds = 10
        reported = threading.Event()
        real_status = tfvc._Progress.status

        def status(progress):
            line = real_status(progress)
            if progress.total is not None:
                reported.set()
            return line

        def load(_org, _project, _path, fatal):
            return "hit" if reported.wait(deadline_seconds) else "no progress"

        # Act
        with mock.patch.object(tfvc, "PROGRESS_INTERVAL_SECONDS", interval), \
             mock.patch.object(tfvc._Progress, "status", status):
            out, err = self._grep({"$/S/a.sql": ""}, load=load)
        # Assert
        self.assertIn("hit", out)
        self.assertIn("Progress: 0/1 files", err)

    def test_grep_unreadable_files_warn_and_set_exit_code(self):
        # Arrange
        contents = {"$/S/a.sql": "hit", "$/S/b.sql": None, "$/S/c.sql": None}
        incomplete = 3
        # Act
        out, err = self._grep(contents)
        # Assert
        self.assertIn("a.sql:1:hit", out)
        self.assertIn("Done: 1 files", err)
        self.assertIn("Warning: 2 files or folders could not be read", err)
        self.assertEqual(self.exit_code, incomplete)

    def test_grep_folders_and_items_without_path_are_not_downloaded(self):
        # Arrange
        extra_items = [{"path": "$/S/folder", "isFolder": True}, {"isFolder": False}]
        # Act
        self._grep({"$/S/a.sql": "hit"}, extra_items=extra_items)
        # Assert
        self.download.assert_called_once()

    def test_grep_over_max_files_downloads_nothing(self):
        # Arrange
        contents = {"$/S/a.sql": "hit", "$/S/b.sql": "hit"}
        # Act
        self._grep(contents, "--max-files", "1")
        # Assert
        self.assertIn("would download 2 files, over the limit of 1", str(self.exit_code))
        self.download.assert_not_called()

    def test_grep_at_max_files_searches(self):
        # Arrange
        success = 0
        # Act
        out, _ = self._grep({"$/S/a.sql": "hit"}, "--max-files", "1")
        # Assert
        self.assertIn("hit", out)
        self.assertEqual(self.exit_code, success)

    def test_grep_workers_flag_sets_parallel_downloads(self):
        # Arrange: every download waits for the others, so fewer workers break the barrier.
        workers = 3
        barrier_timeout = 10
        success = 0
        barrier = threading.Barrier(workers, timeout=barrier_timeout)

        def load(_org, _project, _path, fatal):
            barrier.wait()
            return "hit"

        # Act
        self._grep({f"$/S/{x}.sql": "" for x in range(workers)}, "--workers", str(workers), load=load)
        # Assert
        self.assertEqual(self.exit_code, success)

    def test_grep_worker_count_accepts_only_1_to_32(self):
        # Arrange
        usage_error = 2
        success = 0
        cases = {"1": success, "32": success, "0": usage_error, "33": usage_error, "abc": usage_error}
        for value, expected in cases.items():
            with self.subTest(value):
                # Act
                _, err = self._grep({}, "--workers", value)
                # Assert
                self.assertEqual(self.exit_code, expected)
                self.assertEqual("must be a number from 1 to 32" in err, expected == usage_error)

    def test_grep_failed_search_releases_waiting_workers(self):
        # Arrange: one download is waiting for a long pause when another ends the search.
        long_pause = 30
        release_timeout = 10
        waiting = threading.Event()
        released = threading.Event()

        def load(_org, _project, path, fatal):
            if path == "$/S/a.sql":
                waiting.wait(release_timeout)
                raise SystemExit("credentials rejected")
            waiting.set()
            try:
                tfvc._gate.sleep(long_pause)
            except tfvc.SearchStopped:
                released.set()

        # Act
        self._grep({"$/S/a.sql": "", "$/S/b.sql": ""}, load=load)
        # Assert
        self.assertEqual(self.exit_code, "credentials rejected")
        self.assertTrue(released.wait(release_timeout))

    def test_grep_released_worker_first_in_order_reports_the_real_failure(self):
        # Arrange: the first file's worker is only released because the second file's failed.
        contents = {"$/S/a.sql": "", "$/S/b.sql": ""}

        def load(_org, _project, path, fatal):
            if path == "$/S/a.sql":
                tfvc._gate.sleep(30)
            tfvc._end_search(tfvc._gate, "credentials rejected")

        # Act
        self._grep(contents, load=load)
        # Assert
        self.assertEqual(self.exit_code, "credentials rejected")

    def test_grep_stopped_partway_says_results_are_incomplete(self):
        # Arrange
        def load(_org, _project, path, fatal):
            if path == "$/S/b.sql":
                raise SystemExit("credentials rejected")
            return "hit"

        # Act
        out, err = self._grep({"$/S/a.sql": "", "$/S/b.sql": ""}, load=load)
        # Assert
        self.assertIn("a.sql:1:hit", out)
        self.assertIn("stopped after 1 of 2 files, so these results are incomplete", err)
        self.assertEqual(self.exit_code, "credentials rejected")

    def test_grep_parallel_downloads_get_their_own_content(self):
        # Arrange: answers depend on the URL, and earlier files answer later.
        files = 12
        step_seconds = 0.005
        names = [f"$/S/{x}.sql" for x in range(files)]
        requested = []

        def urlopen(request, timeout):
            query = urllib.parse.parse_qs(urllib.parse.urlsplit(request.full_url).query)
            requested.append((query, request.get_header("Accept")))
            if "scopePath" in query:
                return _http_response(json.dumps({"value": [{"path": x} for x in names]}).encode())
            path = query["path"][0]
            time.sleep(step_seconds * (files - names.index(path)))
            return _http_response(f"hit {path}".encode())

        # Act
        with mock.patch("urllib.request.urlopen", urlopen), \
             mock.patch.object(tfvc, "get_access_token", return_value="T"), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO):
            tfvc.main(["grep", "--org", "o", "--project", "p", "--scope", "$/S", "--pattern", "hit"])
        # Assert
        self.assertEqual(out.getvalue().splitlines(), [f"{x}:1:hit {x}" for x in names])
        listing, accept = requested[0]
        self.assertEqual((listing["scopePath"], accept), (["$/S"], "application/json"))

    def test_grep_default_limits_match_the_documentation(self):
        # Arrange
        workers = 16
        most_files = 30000
        # Act
        args = tfvc.build_parser().parse_args(
            ["grep", "--org", "o", "--project", "p", "--scope", "$/S", "--pattern", "x"])
        # Assert
        self.assertEqual((args.workers, args.max_files), (workers, most_files))
        self.assertEqual(tfvc.PROGRESS_INTERVAL_SECONDS, 10)

    def test_grep_file_limit_rejects_anything_but_a_count(self):
        # Arrange
        usage_error = 2
        for value in ("-1", "1.5", "abc"):
            with self.subTest(value):
                # Act
                _, err = self._grep({}, f"--max-files={value}")
                # Assert
                self.assertEqual(self.exit_code, usage_error)
                self.assertIn("must be 0 or more", err)

    def test_emit_matches_flushes_only_when_something_matched(self):
        # Arrange
        pattern = tfvc.re.compile("hit")
        for content, expected in {"hit": True, "miss": False}.items():
            with self.subTest(content), mock.patch("sys.stdout") as out:
                # Act
                tfvc._emit_matches("$/S/a.sql", content, pattern)
                # Assert
                self.assertEqual(out.flush.called, expected)

    def test_grep_finished_search_does_not_stop_the_next(self):
        # Arrange
        contents = {"$/S/a.sql": "hit"}
        first, _ = self._grep(contents)
        # Act
        second, _ = self._grep(contents)
        # Assert
        self.assertEqual(second, first)


class GrepMirrorTests(unittest.TestCase):
    """Runs grep with a mirror folder on disk."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.mirror = Path(folder.name)

    def _grep(self, *flags, scope, prefix, items=(), download=None, unreadable=()):
        real_read = Path.read_bytes

        def read_bytes(path):
            if path.name in unreadable:
                raise PermissionError(f"locked: {path.name}")
            return real_read(path)

        self.exit_code = 0
        with mock.patch.object(Path, "read_bytes", read_bytes), \
             mock.patch.object(tfvc, "tfvc_items_list", return_value=[{"path": x} for x in items]), \
             mock.patch.object(tfvc, "tfvc_item_content", return_value=download) as self.download, \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            try:
                tfvc.main([
                    "grep", "--org", "o", "--project", "p", "--scope", scope, "--pattern", "hit",
                    "--mirror", str(self.mirror), "--mirror-prefix", prefix, *flags,
                ])
            except SystemExit as e:
                self.exit_code = e.code
        return out.getvalue(), err.getvalue()

    def test_grep_full_mirror_reports_size_and_total(self):
        # Arrange
        (self.mirror / "a.sql").write_text("hit")
        # Act
        out, err = self._grep(scope="$/S", prefix="$/S")
        # Assert
        self.assertEqual(out, "$/S/a.sql:1:hit\n")
        self.assertIn("Searching 1 files in the local mirror", err)
        self.assertIn("Done: 1 files, 1 matching lines", err)

    def test_grep_full_mirror_unreadable_file_warns(self):
        # Arrange
        (self.mirror / "a.sql").write_text("hit")
        (self.mirror / "b.sql").write_text("hit")
        incomplete = 3
        # Act
        out, err = self._grep(scope="$/S", prefix="$/S", unreadable=("b.sql",))
        # Assert
        self.assertEqual(out, "$/S/a.sql:1:hit\n")
        self.assertIn("incomplete", err)
        self.assertEqual(self.exit_code, incomplete)

    def test_grep_full_mirror_unreadable_folder_warns(self):
        # Arrange
        incomplete = 3

        def walk(_root, onerror):
            onerror(PermissionError("locked folder"))
            return iter(())

        # Act
        with mock.patch("os.walk", walk):
            _, err = self._grep(scope="$/S", prefix="$/S")
        # Assert
        self.assertIn("could not list mirror folder", err)
        self.assertEqual(self.exit_code, incomplete)

    def test_grep_scope_below_mirror_prefix_prints_full_paths(self):
        # Arrange: a trailing slash on the prefix must not show up in the results.
        (self.mirror / "sub").mkdir()
        (self.mirror / "sub" / "a.sql").write_text("hit")
        for prefix in ("$/S", "$/S/"):
            with self.subTest(prefix):
                # Act
                out, _ = self._grep(scope="$/S/sub", prefix=prefix)
                # Assert
                self.assertEqual(out, "$/S/sub/a.sql:1:hit\n")

    def test_grep_file_glob_matches_the_name_not_the_path(self):
        # Arrange
        (self.mirror / "a.sql").write_text("hit")
        (self.mirror / "b.sql").write_text("hit")
        # Act
        from_mirror, _ = self._grep("--file-glob", "a*.sql", scope="$/S", prefix="$/S")
        from_server, _ = self._grep(
            "--file-glob", "a*.sql", scope="$/T", prefix="$/S", items=("$/T/a.sql", "$/T/b.sql"), download="hit",
        )
        # Assert
        self.assertEqual(from_mirror, "$/S/a.sql:1:hit\n")
        self.assertEqual(from_server, "$/T/a.sql:1:hit\n")

    def test_grep_mirror_utf16_file_is_decoded(self):
        # Arrange
        (self.mirror / "a.sql").write_text("hit", encoding="utf-16")
        # Act
        out, _ = self._grep(scope="$/S", prefix="$/S")
        # Assert
        self.assertEqual(out, "$/S/a.sql:1:hit\n")

    def test_grep_partial_mirror_downloads_only_missing_files(self):
        # Arrange
        (self.mirror / "a.sql").write_text("hit from mirror")
        # Act
        out, _ = self._grep(
            scope="$/S", prefix="$/S/sub", items=("$/S/sub/a.sql", "$/S/b.sql"), download="hit from server",
        )
        # Assert
        self.assertEqual(out, "$/S/sub/a.sql:1:hit from mirror\n$/S/b.sql:1:hit from server\n")
        self.download.assert_called_once()

    def test_grep_partial_mirror_counts_only_downloads_toward_max_files(self):
        # Arrange
        success = 0
        (self.mirror / "a.sql").write_text("hit")
        # Act
        self._grep("--max-files", "0", scope="$/S", prefix="$/S/sub", items=("$/S/sub/a.sql",))
        # Assert
        self.assertEqual(self.exit_code, success)

    def test_grep_partial_mirror_unreadable_file_is_downloaded(self):
        # Arrange
        success = 0
        (self.mirror / "a.sql").write_text("hit from mirror")
        # Act
        out, _ = self._grep(
            scope="$/S", prefix="$/S/sub", items=("$/S/sub/a.sql",), download="hit from server", unreadable=("a.sql",),
        )
        # Assert
        self.assertEqual(out, "$/S/sub/a.sql:1:hit from server\n")
        self.assertEqual(self.exit_code, success)


class CacheTests(unittest.TestCase):
    PATH = "$/S/a.sql"

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name) / "cache"
        patcher = mock.patch.dict(os.environ, {"TFVC_SEARCH_CACHE_DIR": str(self.folder)})
        patcher.start()
        self.addCleanup(patcher.stop)

    def _grep(self, version, content, *flags, org="o"):
        """Run grep over one file. Returns stdout, stderr and the number of downloads."""
        self.exit_code = 0
        items = [{"path": self.PATH, "isFolder": False, "version": version}]
        with mock.patch.object(tfvc, "tfvc_items_list", return_value=items), \
             mock.patch.object(tfvc, "tfvc_item_content", return_value=content) as download, \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            try:
                tfvc.main(["grep", "--org", org, "--project", "p", "--scope", "$/S", "--pattern", "hit", *flags])
            except SystemExit as e:
                self.exit_code = e.code
        return out.getvalue(), err.getvalue(), download.call_count

    def test_grep_unchanged_file_is_not_downloaded_again(self):
        # Arrange
        version = 5
        first, _, _ = self._grep(version, "hit one")
        # Act
        out, err, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(downloads, 0)
        self.assertEqual(out, first)
        self.assertIn("1 unchanged in the cache", err)

    def test_grep_changed_file_is_downloaded_and_replaces_entry(self):
        # Arrange
        old_version, new_version = 5, 6
        self._grep(old_version, "hit old")
        # Act
        out, err, downloads = self._grep(new_version, "hit new")
        _, _, downloads_after = self._grep(new_version, "not used")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertIn("hit new", out)
        self.assertIn("(1 to download, 0 unchanged in the cache)", err)
        self.assertEqual(downloads_after, 0)

    def test_grep_same_path_in_other_org_is_not_reused(self):
        # Arrange
        version = 5
        self._grep(version, "hit one", org="first")
        # Act
        out, err, downloads = self._grep(version, "hit two", org="second")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertIn("hit two", out)
        self.assertIn("(1 to download, 0 unchanged in the cache)", err)

    def test_grep_failed_download_is_not_cached(self):
        # Arrange
        version = 5
        self._grep(version, None)
        # Act
        out, err, downloads = self._grep(version, "hit")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertIn("hit", out)
        self.assertIn("(1 to download, 0 unchanged in the cache)", err)

    def _rows(self):
        db = sqlite3.connect(self.folder / tfvc.ContentCache.FILE_NAME)
        try:
            return db.execute("SELECT org, path, version, content FROM files ORDER BY org, path").fetchall()
        finally:
            db.close()

    def _cache(self, org="o"):
        cache = tfvc.ContentCache(org)
        with mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            cache.open()
        self.addCleanup(cache.close)
        self.open_warning = err.getvalue()
        return cache

    def test_grep_item_without_version_is_not_cached(self):
        # Arrange
        self._grep(None, "hit")
        # Act
        _, err, downloads = self._grep(None, "hit")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertIn("(1 to download, 0 unchanged in the cache)", err)
        self.assertEqual(self._rows(), [])

    def test_grep_no_cache_flag_ignores_and_keeps_existing_entry(self):
        # Arrange
        version = 5
        success = 0
        self._grep(version, "hit cached")
        # Act
        out, err, downloads = self._grep(version, "hit fresh", "--no-cache")
        # Assert
        self.assertEqual(self.exit_code, success)
        self.assertEqual(downloads, 1)
        self.assertIn("hit fresh", out)
        self.assertIn("(1 to download)", err)
        self.assertEqual(self._rows(), [("o", self.PATH.lower(), version, "hit cached")])

    def test_grep_no_cache_flag_creates_no_cache(self):
        # Arrange
        version = 5
        # Act
        _, _, downloads = self._grep(version, "hit", "--no-cache")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertFalse(self.folder.exists())

    def test_grep_lower_version_than_cached_is_downloaded(self):
        # Arrange
        newer, older = 6, 5
        self._grep(newer, "hit newer")
        # Act
        out, err, _ = self._grep(older, "hit older")
        # Assert
        self.assertIn("(1 to download, 0 unchanged in the cache)", err)
        self.assertIn("hit older", out)

    def test_grep_two_orgs_keep_their_own_content(self):
        # Arrange
        version = 5
        self._grep(version, "hit one", org="first")
        self._grep(version, "hit two", org="second")
        # Act
        first, _, first_downloads = self._grep(version, "not used", org="FIRST")
        second, _, second_downloads = self._grep(version, "not used", org="second")
        # Assert
        self.assertIn("hit one", first)
        self.assertIn("hit two", second)
        self.assertEqual((first_downloads, second_downloads), (0, 0))

    def test_grep_cached_content_comes_back_exactly(self):
        # Arrange
        version = 5
        content = "\n\n  hit \u2192\r\nmiss\r\nhit\n\n"
        first, _, _ = self._grep(version, content)
        # Act
        second, _, _ = self._grep(version, "not used")
        # Assert
        self.assertEqual(second, first)
        self.assertEqual(self._rows()[0][-1], content)

    def test_grep_empty_file_is_cached(self):
        # Arrange
        version = 5
        self._grep(version, "")
        # Act
        _, _, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(downloads, 0)

    def test_grep_path_in_other_case_is_the_same_file(self):
        # Arrange
        version = 5
        self._grep(version, "hit")
        # Act
        with mock.patch.object(self, "PATH", "$/S/A.SQL"):
            out, _, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(out, "$/S/A.SQL:1:hit\n")
        self.assertEqual(downloads, 0)

    def _grep_files(self, versions, *flags, mirror=None):
        """Run grep over several files. Returns stdout, stderr and the downloaded paths."""
        self.exit_code = 0
        downloaded = []

        def download(_org, _project, path, fatal):
            downloaded.append(path)
            return f"hit {path}"

        if mirror:
            flags = (*flags, "--mirror", str(mirror), "--mirror-prefix", "$/S/m")
        items = [{"path": x, "version": version} for x, version in versions.items()]
        with mock.patch.object(tfvc, "tfvc_items_list", return_value=items), \
             mock.patch.object(tfvc, "tfvc_item_content", side_effect=download), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
             mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            try:
                tfvc.main(["grep", "--org", "o", "--project", "p", "--scope", "$/S", "--pattern", "hit", *flags])
            except SystemExit as e:
                self.exit_code = e.code
        return out.getvalue(), err.getvalue(), sorted(downloaded)

    def _many(self, count, version=5):
        return {f"$/S/{x:03}.sql": version for x in range(count)}

    def test_grep_many_files_share_the_cache_between_workers(self):
        # Arrange
        files = self._many(200)
        first, _, _ = self._grep_files(files)
        # Act
        second, err, downloaded = self._grep_files(files)
        # Assert
        self.assertEqual(second, first)
        self.assertEqual(downloaded, [])
        self.assertIn("Searching 200 files (0 to download, 200 unchanged in the cache)", err)

    def test_grep_cache_not_writable_still_reads_it(self):
        # Arrange: another program holds the write lock.
        files = self._many(20)
        self._grep_files(files)
        changed = {**files, "$/S/000.sql": 6, "$/S/001.sql": 6}
        success = 0
        other = sqlite3.connect(self.folder / tfvc.ContentCache.FILE_NAME, isolation_level=None)
        self.addCleanup(other.close)
        other.execute("BEGIN IMMEDIATE")
        # Act
        with mock.patch.object(tfvc.ContentCache, "BUSY_TIMEOUT_SECONDS", 0):
            out, err, downloaded = self._grep_files(changed, "--max-files", "2")
        # Assert
        self.assertEqual(self.exit_code, success)
        self.assertEqual(downloaded, ["$/S/000.sql", "$/S/001.sql"])
        self.assertEqual(len(out.splitlines()), len(files))
        self.assertEqual(err.count("Warning"), 1)
        self.assertIn("saves nothing more in the file cache (database is locked)", err)

    def _break_reads(self):
        """Make every read of cached content fail, as with a damaged page."""
        real_open = tfvc.ContentCache.open

        def open_and_break(cache):
            real_open(cache)
            cache._db.execute("ALTER TABLE files RENAME COLUMN content TO lost")

        return mock.patch.object(tfvc.ContentCache, "open", open_and_break)

    def test_grep_cache_read_fails_partway_downloads_with_one_warning(self):
        # Arrange
        files = self._many(20)
        success = 0
        first, _, _ = self._grep_files(files)
        # Act
        with self._break_reads():
            out, err, downloaded = self._grep_files(files)
        # Assert
        self.assertEqual(self.exit_code, success)
        self.assertEqual(out, first)
        self.assertEqual(downloaded, sorted(files))
        self.assertEqual(err.count("file cache is off"), 1)

    def test_grep_cache_read_fails_partway_stops_at_max_files(self):
        # Arrange
        files = self._many(20)
        limit = 3
        self._grep_files(files)
        # Act
        with self._break_reads():
            _, _, downloaded = self._grep_files(files, "--max-files", str(limit))
        # Assert
        self.assertLessEqual(len(downloaded), limit)
        self.assertIn(f"stopped at the limit of {limit} downloads", self.exit_code)

    def test_grep_mirror_wins_and_is_not_cached(self):
        # Arrange: the mirrored file is also in the cache, with other content.
        mirror = self.folder.parent / "mirror"
        mirror.mkdir()
        files = {"$/S/m/a.sql": 5, "$/S/b.sql": 5}
        self._grep_files(files)
        (mirror / "a.sql").write_text("hit mirror")
        # Act
        out, err, _ = self._grep_files(files, mirror=mirror)
        # Assert
        self.assertIn("$/S/m/a.sql:1:hit mirror", out)
        self.assertIn("(0 to download, 1 unchanged in the cache)", err)
        self.assertNotIn("hit mirror", str(self._rows()))

    def test_grep_file_gone_from_server_is_removed_from_cache(self):
        # Arrange
        self._grep_files({"$/S/a.sql": 5, "$/S/b.sql": 5})
        cache = self._cache()
        cache.put("$/Sibling/c.sql", 5, "x")
        cache.close()
        # Act: the glob hides a.sql from the search, but the server still lists it.
        self._grep_files({"$/S/a.sql": 5}, "--file-glob", "z*")
        # Assert
        self.assertEqual([x[1] for x in self._rows()], ["$/s/a.sql", "$/sibling/c.sql"])

    def test_get_row_replaced_or_removed_by_another_search_is_none(self):
        # Arrange
        old, new = 5, 6
        path = "$/S/a.sql"
        writer = self._cache()
        writer.put(path, old, "old")
        for change in (
            lambda: writer.put(path, new, "new"),
            lambda: writer._db.execute("DELETE FROM files"),
        ):
            with self.subTest(change):
                writer.put(path, old, "old")
                reader = self._cache()
                change()
                # Act
                content = reader.get(path, old)
                # Assert
                self.assertIsNone(content)

    def test_open_other_format_starts_over(self):
        # Arrange: a later version of the script may have another table.
        self.folder.mkdir()
        db = sqlite3.connect(self.folder / tfvc.ContentCache.FILE_NAME)
        db.execute("CREATE TABLE files (something TEXT)")
        db.execute("PRAGMA user_version=99")
        db.commit()
        db.close()
        version = 5
        # Act
        self._grep(version, "hit")
        _, err, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(downloads, 0)
        self.assertNotIn("Warning", err)

    def test_open_same_format_keeps_entries(self):
        # Arrange
        self._cache().put("$/S/a.sql", 5, "x")
        # Act
        content = self._cache().get("$/S/a.sql", 5)
        # Assert
        self.assertEqual(content, "x")

    def test_open_folder_unusable_searches_without_advice_to_clear(self):
        # Arrange: a file is in the way.
        self.folder.write_text("x")
        version = 5
        # Act
        out, err, downloads = self._grep(version, "hit")
        # Assert
        self.assertIn("hit", out)
        self.assertEqual(downloads, 1)
        self.assertIn("file cache is off", err)
        self.assertNotIn("clear-cache", err)
        self.assertNotIn("unchanged in the cache", err)

    def _cache_dir(self, home=None, **environment):
        names = ("TFVC_SEARCH_CACHE_DIR", "XDG_CACHE_HOME")
        kept = {x: y for x, y in os.environ.items() if x not in names}
        with mock.patch.dict(os.environ, {**kept, **environment}, clear=True), \
             mock.patch("os.path.expanduser", return_value=home or "~"):
            return tfvc._cache_dir()

    def test_cache_dir_locations(self):
        # Arrange
        home, other = str(self.folder / "home"), str(self.folder / "other")
        # Act
        default = self._cache_dir(home)
        xdg = self._cache_dir(home, XDG_CACHE_HOME=other)
        override = self._cache_dir(home, XDG_CACHE_HOME=home, TFVC_SEARCH_CACHE_DIR=other)
        # Assert
        self.assertEqual(default, Path(home) / ".cache" / "tfvc-search")
        self.assertEqual(xdg, Path(other) / "tfvc-search")
        self.assertEqual(override, Path(other))

    def test_cache_dir_relative_or_without_home_is_refused(self):
        # Arrange
        cases = ({}, {"XDG_CACHE_HOME": "cache"}, {"TFVC_SEARCH_CACHE_DIR": "cache"})
        for environment in cases:
            with self.subTest(environment), self.assertRaises(ValueError):
                # Act and assert
                self._cache_dir(**environment)

    @unittest.skipUnless(os.name == "nt", "Git Bash paths exist only on Windows")
    def test_cache_dir_git_bash_path_is_converted(self):
        # Act
        folder = self._cache_dir(TFVC_SEARCH_CACHE_DIR="/c/temp/x")
        # Assert
        self.assertEqual(folder, Path("C:/temp/x"))

    def test_grep_without_home_folder_still_searches(self):
        # Arrange
        version = 5
        success = 0
        # Act
        with mock.patch.dict(os.environ, {"TFVC_SEARCH_CACHE_DIR": "", "XDG_CACHE_HOME": ""}), \
             mock.patch("os.path.expanduser", return_value="~"):
            out, err, _ = self._grep(version, "hit")
        # Assert
        self.assertEqual(self.exit_code, success)
        self.assertIn("hit", out)
        self.assertIn("file cache is off", err)

    @unittest.skipIf(os.name == "nt", "Windows folders use access lists, not modes")
    def test_open_cache_is_private_even_in_a_shared_folder(self):
        # Arrange
        self.folder.mkdir()
        self.folder.chmod(0o755)
        # Act
        self._cache().put("$/S/a.sql", 5, "x")
        # Assert
        modes = {x.name: oct(x.stat().st_mode & 0o777) for x in self.folder.iterdir()}
        self.assertEqual(set(modes.values()), {"0o600"}, modes)

    def test_read_ignores_the_cache(self):
        # Arrange
        self._grep(5, "cached")
        # Act
        with mock.patch.object(tfvc, "tfvc_item_content", return_value="fresh"), \
             mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["read", "--org", "o", "--project", "p", "--path", self.PATH])
        # Assert
        self.assertEqual(out.getvalue(), "fresh")

    def test_open_missing_parent_folders_are_created(self):
        # Arrange: ~/.cache may not exist yet.
        folder = self.folder / "a" / "b"
        # Act
        with mock.patch.dict(os.environ, {"TFVC_SEARCH_CACHE_DIR": str(folder)}):
            self._cache()
        # Assert
        self.assertEqual(self.open_warning, "")
        self.assertTrue((folder / tfvc.ContentCache.FILE_NAME).is_file())

    def test_open_two_searches_at_once_both_save(self):
        # Arrange
        first, second = self._cache(), self._cache()
        # Act
        first.put("$/S/a.sql", 5, "one")
        second.put("$/S/b.sql", 5, "two")
        # Assert
        self.assertEqual([x[3] for x in self._rows()], ["one", "two"])

    def test_grep_corrupt_cache_warns_and_still_searches(self):
        # Arrange
        version = 5
        self.folder.mkdir()
        (self.folder / tfvc.ContentCache.FILE_NAME).write_bytes(b"not a database" * 100)
        # Act
        out, err, downloads = self._grep(version, "hit")
        # Assert
        self.assertEqual(downloads, 1)
        self.assertIn("hit", out)
        self.assertIn("file cache is off", err)
        self.assertIn("Run clear-cache", err)

    def test_clear_cache_repairs_a_damaged_cache(self):
        # Arrange
        version = 5
        self.folder.mkdir()
        (self.folder / tfvc.ContentCache.FILE_NAME).write_bytes(b"not a database" * 100)
        # Act
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            tfvc.main(["clear-cache"])
        self._grep(version, "hit")
        _, _, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(downloads, 0)

    def test_clear_cache_deletes_leftover_files_and_reports_size(self):
        # Arrange: a killed search leaves these behind.
        self.folder.mkdir()
        for suffix in ("", "-wal", "-shm"):
            (self.folder / (tfvc.ContentCache.FILE_NAME + suffix)).write_bytes(b"x" * 1_000_000)
        # Act
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["clear-cache"])
        # Assert
        self.assertIn("Cleared 3.0 MB", out.getvalue())
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_grep_cached_file_does_not_count_toward_max_files(self):
        # Arrange
        version = 5
        success = 0
        self._grep(version, "hit")
        # Act
        out, _, _ = self._grep(version, "not used", "--max-files", "0")
        # Assert
        self.assertIn("hit", out)
        self.assertEqual(self.exit_code, success)

    def test_grep_stopped_search_keeps_finished_downloads(self):
        # Arrange: the second file ends the search after the first one was saved.
        version = 5
        paths = ("$/S/a.sql", "$/S/b.sql")
        items = [{"path": x, "version": version} for x in paths]

        def download(_org, _project, path, fatal):
            if path == paths[1]:
                raise SystemExit("credentials rejected")
            return "hit"

        # Act
        with mock.patch.object(tfvc, "tfvc_items_list", return_value=items), \
             mock.patch.object(tfvc, "tfvc_item_content", side_effect=download), \
             mock.patch("sys.stdout", new_callable=io.StringIO), \
             mock.patch("sys.stderr", new_callable=io.StringIO), \
             self.assertRaises(SystemExit):
            tfvc.main([
                "grep", "--org", "o", "--project", "p", "--scope", "$/S", "--pattern", "hit", "--workers", "1",
            ])
        _, _, downloads = self._grep(version, "not used")
        # Assert
        self.assertEqual(downloads, 0)

    def test_clear_cache_file_in_use_exits_with_hint(self):
        # Arrange
        self._grep(5, "hit")
        # Act
        with mock.patch.object(Path, "unlink", side_effect=PermissionError("in use")), \
             self.assertRaises(SystemExit) as cm:
            tfvc.main(["clear-cache"])
        # Assert
        self.assertIn("wait for running searches", str(cm.exception))

    def test_clear_cache_deletes_entries(self):
        # Arrange
        version = 5
        self._grep(version, "hit")
        # Act
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["clear-cache"])
        _, _, downloads = self._grep(version, "hit")
        # Assert
        self.assertIn("Cleared", out.getvalue())
        self.assertEqual(downloads, 1)

    def test_clear_cache_without_cache_succeeds(self):
        # Act
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            tfvc.main(["clear-cache"])
        # Assert
        self.assertIn(f"No cache in {self.folder}", out.getvalue())


class ProcessTests(unittest.TestCase):
    """Starts real processes. Their output goes to files, because a pipe also stays open for
    any program that they leave behind."""

    LIMIT_SECONDS = 25

    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder, ignore_errors=True)
        self.mirror = self.folder / "mirror"
        self.mirror.mkdir()

    def _run(self, *command, env=None):
        out, err = self.folder / "out", self.folder / "err"
        with open(out, "wb") as stdout, open(err, "wb") as stderr:
            process = subprocess.Popen(
                [sys.executable, *command], stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                env={**os.environ, **(env or {})},
            )
            self.addCleanup(process.kill)
            code = process.wait(self.LIMIT_SECONDS)
        return code, out.read_bytes(), err.read_text(encoding="utf-8")

    def _mirror_args(self):
        return ["--org", "o", "--project", "p", "--mirror", str(self.mirror), "--mirror-prefix", "$/S"]

    def _driver(self, body):
        """Run `body` in a process that has loaded the script as `tfvc`, then run_process()."""
        return (
            "import importlib.util, sys, time\n"
            f"spec = importlib.util.spec_from_file_location('tfvc', {str(SCRIPT)!r})\n"
            "tfvc = importlib.util.module_from_spec(spec); spec.loader.exec_module(tfvc)\n"
            f"{body}\n"
            "tfvc.run_process()\n"
        )

    def test_grep_match_outside_code_page_is_printed_as_utf8(self):
        # Arrange: a cp1252 stdout, as on Windows.
        success = 0
        line = "hit \u2192"
        (self.mirror / "a.sql").write_text(line, encoding="utf-8")
        # Act
        code, out, err = self._run(
            str(SCRIPT), "grep", "--scope", "$/S", "--pattern", "hit", *self._mirror_args(),
            env={"PYTHONIOENCODING": "cp1252"},
        )
        # Assert
        self.assertEqual(code, success, err)
        self.assertEqual(out, f"$/S/a.sql:1:{line}\n".encode())

    def test_read_keeps_line_endings(self):
        # Arrange
        success = 0
        content = b"one\r\ntwo\nthree"
        (self.mirror / "a.sql").write_bytes(content)
        # Act
        code, out, err = self._run(str(SCRIPT), "read", "--path", "$/S/a.sql", *self._mirror_args())
        # Assert
        self.assertEqual(code, success, err)
        self.assertEqual(out, content)

    def test_run_process_error_exits_without_waiting_for_workers(self):
        # Arrange: one download fails at once, while another would take a minute.
        failure = 1
        body = (
            "def load(org, project, path, fatal):\n"
            "    if path == 'slow': time.sleep(60)\n"
            "    time.sleep(0.5)\n"
            "    raise SystemExit('credentials rejected')\n"
            "tfvc.tfvc_items_list = lambda *a: [{'path': 'bad'}, {'path': 'slow'}]\n"
            "tfvc.tfvc_item_content = load\n"
            "sys.argv = ['x', 'grep', '--org', 'o', '--project', 'p', '--scope', '$/S', '--pattern', 'x']"
        )
        # Act
        code, _, err = self._run("-c", self._driver(body))
        # Assert
        self.assertEqual(code, failure)
        self.assertIn("credentials rejected", err)

    def test_run_process_hung_az_exits(self):
        # Arrange: on Windows, killing az.cmd would leave its child holding the output pipes.
        failure = 1
        if os.name == "nt":
            (self.folder / "az.cmd").write_text("@ping -n 60 127.0.0.1\n")
        else:
            (self.folder / "az").write_text("#!/bin/sh\nsleep 60\n")
            (self.folder / "az").chmod(0o755)
        body = (
            "tfvc.AZ_TIMEOUT_SECONDS = 1\n"
            "sys.argv = ['x', 'ls', '--org', 'o', '--project', 'p', '--scope', '$/S']"
        )
        # Act
        code, _, err = self._run(
            "-c", self._driver(body), env={"PATH": f"{self.folder}{os.pathsep}{os.environ['PATH']}"})
        # Assert
        self.assertEqual(code, failure)
        self.assertIn("did not finish within 1s", err)

    def test_run_process_closed_output_stops_without_traceback(self):
        # Arrange
        lines = 20000
        failure = 1
        (self.mirror / "a.sql").write_text("hit\n" * lines)
        err_file = self.folder / "err"
        with open(err_file, "wb") as err:
            process = subprocess.Popen(
                [sys.executable, str(SCRIPT), "grep", "--scope", "$/S", "--pattern", "hit", *self._mirror_args()],
                stdout=subprocess.PIPE, stderr=err,
            )
            self.addCleanup(process.kill)
            # Act
            process.stdout.readline()
            process.stdout.close()
            code = process.wait(self.LIMIT_SECONDS)
        # Assert
        message = err_file.read_text(encoding="utf-8")
        self.assertEqual(code, failure, message)
        self.assertIn("the program reading the output closed it", message)
        self.assertNotIn("Traceback", message)


if __name__ == "__main__":
    unittest.main(verbosity=2)
