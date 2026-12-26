"""The reuse checks of both mutation controls, on a small stand-in for the production tree.

A clean binary may run only while its mirror holds exactly the sources it was built from."""
import importlib.util
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


READER = load("odin/media_playback/reader_guard/controls.py", "reader_controls")
LAYOUT = load("tests/rich_layout_integration/controls.py", "layout_controls")


class Reuse:
    """Shared cases. A subclass names its helper, its sources and how it starts a binary."""

    def setUp(self):
        holder = tempfile.TemporaryDirectory(prefix="clean sources ")
        self.addCleanup(holder.cleanup)
        base = Path(holder.name).resolve()
        self.production, self.mirror = base / "production", base / "mirror"
        for name in self.SOURCES:
            (self.production / name).parent.mkdir(parents=True, exist_ok=True)
            (self.production / name).write_text(f"package p // {name}\n")
        shutil.copytree(self.production, self.mirror)
        self.binary = base / "clean-binary"
        self.binary.write_bytes(b"image")
        patch = mock.patch.object(self.MODULE, "ROOT", self.production)
        patch.start()
        self.addCleanup(patch.stop)
        self.clean = self.built()

    def rejected(self, named):
        with self.assertRaises(self.REJECTION) as caught:
            self.reuse()
        self.assertIn(named, str(caught.exception))

    def test_intact_copy_is_reused(self):
        self.assertEqual(self.reuse(), self.binary)

    def test_omitted_source(self):
        (self.mirror / self.OMITTED).unlink()
        self.rejected(self.OMITTED)

    def test_extra_source(self):
        extra = str(Path(self.OMITTED).with_name("extra.odin"))
        (self.mirror / extra).write_text("package p\n")
        self.rejected(extra)

    def test_changed_copy(self):
        (self.mirror / self.OMITTED).write_text("package changed\n")
        self.rejected(self.OMITTED)

    def test_changed_production(self):
        (self.production / self.OMITTED).write_text("package changed\n")
        self.rejected(self.OMITTED)

    def test_copy_and_production_changed_together(self):
        for root in (self.mirror, self.production):
            (root / self.OMITTED).write_text("package changed\n")
        self.rejected(self.OMITTED)

    def test_changed_binary(self):
        self.binary.write_bytes(b"other")
        self.rejected("changed")

    def test_first_copy_that_lost_a_source(self):
        (self.mirror / self.OMITTED).unlink()
        with self.assertRaises(self.REJECTION) as caught:
            self.built()
        self.assertIn(self.OMITTED, str(caught.exception))


class Reader(Reuse, unittest.TestCase):
    MODULE = READER
    REJECTION = READER.ControlError
    OMITTED = "odin/media_playback/cancel.odin"
    SOURCES = (OMITTED, "odin/media_playback/avfoundation/provider.odin", "odin/rich/rich.odin",
               "odin/document/document.odin")

    def built(self):
        def compile_nothing(name, cmd, **options):
            Path(cmd[-1].removeprefix("-out:")).write_bytes(b"image")
            return 0, ""

        with mock.patch.object(READER, "EVIDENCE", self.binary.parent, create=True), \
                mock.patch.object(READER, "run", compile_nothing):
            clean = READER.build_clean(self.mirror, {})
        package = READER.PKG
        self.binary = clean[package][0]
        return clean

    def reuse(self):
        return READER.check_clean(self.mirror, self.clean, READER.PKG, "control")

    def test_surviving_mutant(self):
        with self.assertRaises(READER.ControlError):
            READER.check_test_run(0, "Finished 1 test in 1ms. The test was successful.", False, "mutant")


class Layout(Reuse, unittest.TestCase):
    MODULE = LAYOUT
    REJECTION = SystemExit
    OMITTED = "odin/rich_layout/surface.odin"
    SOURCES = (OMITTED, "odin/rich/rich.odin", "tests/rich_layout_integration/layout_test.odin")

    def built(self):
        def compile_nothing(args, tree):
            Path(args[-1].removeprefix("-out:")).write_bytes(b"image")
            return mock.Mock(returncode=0, stdout="")

        with mock.patch.object(LAYOUT, "run", compile_nothing):
            clean = LAYOUT.build_clean(self.mirror, "none", LAYOUT.snapshot(self.mirror))
        self.binary = clean[0]
        return clean

    def reuse(self):
        return LAYOUT.check_clean(self.mirror, self.clean)

    def test_nothing_launches_for_an_incomplete_copy(self):
        (self.mirror / self.OMITTED).unlink()
        with mock.patch.object(LAYOUT, "run") as launch, self.assertRaises(SystemExit):
            LAYOUT.check(self.mirror, "baseline", LAYOUT.CASES, self.clean)
        launch.assert_not_called()

    def test_surviving_mutant(self):
        survived = mock.Mock(returncode=0, stdout="Finished 1 test in 1ms. The test was successful.")
        with mock.patch.object(LAYOUT, "run", return_value=survived), self.assertRaises(SystemExit):
            LAYOUT.check(self.mirror, "fault", [LAYOUT.LIFE], failure="step 1")


if __name__ == "__main__":
    unittest.main()
