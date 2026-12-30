"""Owned scratch helpers: placement, link check and refusal controls."""
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import owned_scratch as o


class OwnedScratch(unittest.TestCase):
    def setUp(self):
        self.td = tempfile.TemporaryDirectory(prefix="run.")
        self.root = Path(self.td.name).resolve()
        self.addCleanup(self.td.cleanup)

    def make(self):
        run = Path(tempfile.mkdtemp(prefix="run.", dir=self.root))
        (run / "a" / "b").mkdir(parents=True)
        (run / "a" / "b" / "f").write_text("x")
        return run

    def test_removes_only_owned_run(self):
        run, other = self.make(), self.make()
        self.assertIsNone(o.remove_run(run, self.root))
        self.assertFalse(run.exists())
        self.assertTrue(other.exists())

    def test_refuses_foreign_and_root(self):
        self.assertIsNotNone(o.remove_run(self.root, self.root))
        foreign = self.root / "keep"
        foreign.mkdir()
        self.assertIsNotNone(o.remove_run(foreign, self.root))
        self.assertTrue(foreign.exists())

    def test_refuses_symlinked_run(self):
        run = self.make()
        link = self.root / "run.link"
        link.symlink_to(run, target_is_directory=True)
        self.assertIsNotNone(o.remove_run(link, self.root))
        self.assertTrue(run.exists())

    def test_cleanup_failure_is_reported(self):
        run = self.make()
        locked = run / "a"
        os.chmod(locked, 0o500)
        try:
            self.assertIsNotNone(o.remove_run(run, self.root))
        finally:
            os.chmod(locked, 0o700)

    def test_raven_root_is_private_inside_run_and_removal_is_idempotent(self):
        run = self.make()
        private = Path(o.raven_env(run)["RAVEN_BUILD_ROOT"])
        self.assertEqual(private.parent, run)
        self.assertEqual(private.stat().st_mode & 0o777, 0o700)
        self.assertIsNone(o.remove_run(None, self.root))
        self.assertIsNone(o.remove_run(run, self.root))
        self.assertIsNone(o.remove_run(run, self.root))  # already gone
        self.assertFalse(private.exists())

    def test_link_must_resolve_under_owned_scratch(self):
        run = self.make()
        env = o.raven_env(run)
        proj = run / "proj"
        proj.mkdir()
        self.assertIsNotNone(o.link_problem(proj, run))
        target = Path(env["RAVEN_BUILD_ROOT"]) / "proj-x"
        target.mkdir()
        (proj / ".raven").symlink_to(target, target_is_directory=True)
        self.assertIsNone(o.link_problem(proj, run))
        (proj / ".raven").unlink()
        (proj / ".raven").symlink_to(self.root, target_is_directory=True)
        self.assertIsNotNone(o.link_problem(proj, run))
        (proj / ".raven").unlink()
        self.assertIsNotNone(o.link_problem(proj, run))
        (target.parent / "proj-1234567890abcdef").mkdir()
        self.assertIsNone(o.link_problem(proj, run))


if __name__ == "__main__":
    unittest.main()
