"""Regression for the isolated controls mirror; run with unittest."""

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import controls


class MirrorTests(unittest.TestCase):
    def test_dangling_link_and_private_regular_file(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "checkout"
            evidence = Path(temporary) / "evidence"
            (root / "odin" / "pkg").mkdir(parents=True)
            (root / "vendor").mkdir()
            evidence.mkdir()
            (root / "mise.toml").write_text("", encoding="utf-8")
            source = root / "odin" / "pkg" / "source.odin"
            source.write_text("original", encoding="utf-8")
            (source.parent / "dangling").symlink_to("missing-target")
            with patch.object(controls, "ROOT", root), patch.object(controls, "EVIDENCE", evidence, create=True):
                mirror = controls.make_mirror("mirror")
            link = mirror / "odin" / "pkg" / "dangling"
            self.assertTrue(link.is_symlink())
            self.assertEqual(link.readlink(), Path("missing-target"))
            copied = mirror / "odin" / "pkg" / "source.odin"
            copied.write_text("mutated", encoding="utf-8")
            self.assertEqual(source.read_text(encoding="utf-8"), "original")


if __name__ == "__main__":
    unittest.main()
