"""Offline tests for the shared Dot and Muse installation, with no account access."""
from pathlib import Path
import runpy
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
link_bin = runpy.run_path(str(ROOT / "scripts/link-bin.py"))["link_bin"]


class InstallationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.source = root / "Example Project" / "bin"
        self.source.mkdir(parents=True)
        for command in ("narwal-reader", "narwal-status", "narwal-remote"):
            (self.source / command).touch(mode=0o700)
        self.directory = root / "Library/Application Support/Narwal Status"
        self.link = self.directory / "bin"

    def test_local_link_is_private_and_repeatable(self):
        link_bin(self.source, self.directory)
        link_bin(self.source, self.directory)
        self.assertTrue(self.link.is_symlink())
        self.assertEqual(self.link.resolve(), self.source)
        self.assertEqual(self.directory.stat().st_mode & 0o077, 0)

    def test_different_installation_is_not_overwritten(self):
        self.directory.mkdir(mode=0o700, parents=True)
        other = self.directory / "other"
        self.link.symlink_to(other)
        with self.assertRaises(SystemExit):
            link_bin(self.source, self.directory)
        self.assertEqual(self.link.resolve(), other)

    def test_incomplete_installation_is_rejected(self):
        (self.source / "narwal-remote").chmod(0o600)
        with self.assertRaises(SystemExit):
            link_bin(self.source, self.directory)
        self.assertFalse(self.link.is_symlink())

    def test_no_machine_specific_home_in_docs_or_integration_files(self):
        files = [ROOT / "README.md"]
        files.extend(p for p in (ROOT / "integrations").rglob("*") if p.suffix in (".md", ".py"))
        for path in files:
            with self.subTest(name=path.name):
                self.assertNotIn("/" + "Users" + "/", path.read_text(encoding="utf-8"))
