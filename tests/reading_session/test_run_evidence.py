from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check


class ReaderEvidence(unittest.TestCase):
    def test_new_runs_and_linked_home(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            home = root / "external builds"
            home.mkdir()
            alias = root / "evidence-alias"
            alias.symlink_to(home)
            a = check.fresh_evidence(home, "")
            b = check.fresh_evidence(home, "")
            self.assertNotEqual(a, b)
            self.assertEqual(check.fresh_evidence(home, str(alias / a.name)), a)
            (a / "manifest.json").write_text("old")
            with self.assertRaises(ValueError):
                check.fresh_evidence(home, str(alias / a.name))
            self.assertEqual((a / "manifest.json").read_text(), "old")

    def test_refuse_escape_or_empty_home(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            home = root / "home"
            home.mkdir()
            (home / "escape").symlink_to(root)
            for path in (home, root / "outside", home / "escape" / "outside"):
                with self.assertRaises(ValueError):
                    check.fresh_evidence(home, str(path))
            self.assertFalse((root / "outside").exists())
            with patch("check.subprocess.check_output", return_value=""), self.assertRaises(ValueError):
                check.prepare_evidence()
