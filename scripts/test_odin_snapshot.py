from pathlib import Path
import tempfile
import unittest

from odin_snapshot import snapshot_odin


class ReaderSnapshot(unittest.TestCase):
    def test_vendor_shared_editor_private(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            repo, mirror = root / "repo", root / "mirror"
            gpu = repo / "vendor/gekko/gpu"
            gpu.mkdir(parents=True)
            (gpu.parent / "lean-odin").symlink_to("vendor/raven/lean-odin")
            editor = repo / "odin/rich_editor"
            editor.mkdir(parents=True)
            (repo / "odin/gekko").symlink_to("../vendor/gekko")
            source = editor / "session.odin"
            source.write_text("original")
            (editor / "linked.odin").symlink_to(source)
            snapshot_odin(repo, mirror)
            self.assertTrue((mirror / "odin/gekko/gpu").samefile(gpu))
            for name in ("session.odin", "linked.odin"):
                (mirror / "odin/rich_editor" / name).write_text("mutant")
                self.assertEqual(source.read_text(), "original")

    def test_unexpected_alias_is_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "odin").mkdir()
            (root / "odin/gekko").symlink_to("../other")
            with self.assertRaises(ValueError):
                snapshot_odin(root, root / "mirror")
