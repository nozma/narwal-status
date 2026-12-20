"""Synthetic regression cases. Never print a match, even when the check fails."""
from pathlib import Path
import os
import runpy
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/check_privacy.py"
CHECK = runpy.run_path(str(SCRIPT))
inspect = CHECK["inspect"]


class PrivacyTests(unittest.TestCase):
    def test_all_project_files(self):
        check = subprocess.run([sys.executable, "-I", "-B", str(SCRIPT)], capture_output=True)
        self.assertEqual(check.returncode, 0, check.stderr.decode())

    def test_personal_paths_with_spaces_escapes_and_encoding(self):
        for value in ("/" + "Users" + "/Demo User", "C:" + "\\Users" + "\\Demo",
                      "file:" + "///" + "home%2Fdemo", "/" + "Volumes" + "/Example"):
            self.assertTrue(list(inspect("guide.md", value.encode())))

    def test_private_identifiers_and_credentials_are_not_echoed(self):
        for value in ("sample." + "local", "192." + "168.42.17", "100." + "75.0.6",
                      "aa:bb:" + "cc:dd:ee:ff", "someone@" + "sample.org",
                      "-----BEGIN " + "PRIVATE KEY-----", "ghp_" + "X" * 36,
                      "password=" + repr("x" * 19), "https://" + "user:pass@" + "example.org",
                      "2040-" + "02-02T12:34:56Z", "local." + "sample.service",
                      "/demo" + "/v1/feature", "BASE_" + "SHA256 = 'dummy'"):
            errors = list(inspect("test.md", value.encode()))
            self.assertTrue(errors)
            self.assertNotIn(value, str(errors))

    def test_configurable_terms_and_filenames_are_redacted(self):
        terms = ("sample-service",)
        for name, data in [("sample-service.txt", b""), ("check", b"Sample-Service"),
                           ("id_rsa", b""), ("old.bundle", b""), ("private.env.key", b"")]:
            result = list(inspect(name, data, terms))
            self.assertTrue(result)
            self.assertNotIn("sample-service", str(result).casefold())
        self.assertFalse(list(inspect("safe.md", b"mock@example.invalid\n/narwal/v1/live\n127.0.0.1")))

    def test_binary_build_paths(self):
        private = b"\0" + b"/" + b"Users" + b"/example/Project" + b"\0"
        self.assertTrue(list(inspect("binary", private, binary=True)))
        self.assertFalse(list(inspect("binary", b"\0sample\0", binary=True)))
        self.assertTrue(list(inspect("binary", b"\0sample\0")))

    def test_index_and_history_are_independent_of_clean_worktree(self):
        # A throwaway, isolated repo: no network, real Git identity or local hooks.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            checker = root / "scripts" / SCRIPT.name
            checker.parent.mkdir()
            checker.write_bytes(SCRIPT.read_bytes())
            env = {"PATH": os.environ["PATH"], "HOME": tmp, "GIT_CONFIG_NOSYSTEM": "1",
                   "GIT_CONFIG_GLOBAL": os.devnull, "GIT_AUTHOR_NAME": "Example",
                   "GIT_AUTHOR_EMAIL": "tester@example.invalid", "GIT_COMMITTER_NAME": "Example",
                   "GIT_COMMITTER_EMAIL": "tester@example.invalid"}

            def git(*args):
                subprocess.run(["git", *args], cwd=root, env=env, check=True, capture_output=True)

            def check(expected, *args):
                result = subprocess.run([sys.executable, "-I", "-B", str(checker), *args],
                                        cwd=root, env=env, capture_output=True)
                self.assertEqual(result.returncode, expected)
                self.assertNotIn(b"example-private", result.stderr + result.stdout)

            git("init", "-q", "--template=")
            f = root / "notes.txt"
            f.write_text("sample")
            git("add", "notes.txt")
            git("commit", "-qm", "Sample")
            check(0, "--history", "HEAD")
            f.write_text("example-private." + "lan")
            git("add", "notes.txt")
            f.write_text("sample")
            check(0)
            check(1, "--staged")
            git("commit", "-qm", "Temporary fixture")
            git("add", "notes.txt")
            git("commit", "-qm", "Remove fixture")
            check(0, "--staged")
            check(1, "--history", "HEAD")
            git("commit", "--allow-empty", "-qm", "example-private." + "lan")
            check(1, "--history", "HEAD")
