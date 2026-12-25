"""The staged build must be accepted through a symlinked .raven and refused for foreign files."""
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench/rich_paint"))
import run_ab  # noqa: E402

PRIVATE = ("odin/rich_paint/paint.odin", "bench/rich_paint/main.odin", "vendor/gekko/atlas/atlas.odin")
SHADER = "vendor/gekko/atlas/atlas.metal"


def touch(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(path.name)
    return path


class StagePaths(unittest.TestCase):
    def setUp(self):
        # Scratch is left for the operator: nothing is removed here.
        base = Path(tempfile.mkdtemp(prefix="stage-paths.")).resolve()
        (base / "real").mkdir()
        (base / "link").symlink_to(base / "real", target_is_directory=True)
        self.stage = base / "link/stage-a"
        self.foreign = base / "foreign"
        for name in (*PRIVATE, SHADER):
            touch(self.stage / name)

    def deps(self, shader=None, sources=None):
        sources = sources or [str(self.stage / name) for name in PRIVATE]
        return {"source_files": sources, "load_files": [str(shader or self.stage / SHADER)]}

    def test_private_stage_through_a_link_is_accepted(self):
        run_ab.check_private_sources(self.stage, self.deps(), "A")
        # Odin reports resolved paths.
        resolved = [str((self.stage / name).resolve()) for name in PRIVATE]
        run_ab.check_private_sources(self.stage, self.deps((self.stage / SHADER).resolve(), resolved), "A")

    def test_foreign_atlas_is_refused(self):
        with self.assertRaisesRegex(RuntimeError, "unexpected atlas shader paths"):
            run_ab.check_private_sources(self.stage, self.deps(touch(self.foreign / "atlas.metal")), "A")

    def test_linked_foreign_atlas_is_refused(self):
        (self.stage / SHADER).unlink()
        (self.stage / SHADER).symlink_to(touch(self.foreign / "atlas.metal"))
        with self.assertRaisesRegex(RuntimeError, "unexpected atlas shader paths"):
            run_ab.check_private_sources(self.stage, self.deps(), "A")

    def test_foreign_source_is_refused(self):
        sources = [str(self.stage / name) for name in PRIVATE]
        sources.append(str(touch(self.foreign / "atlas/extra.odin")))
        with self.assertRaisesRegex(RuntimeError, "expected private sources for vendor/gekko/atlas"):
            run_ab.check_private_sources(self.stage, self.deps(sources=sources), "A")


if __name__ == "__main__":
    unittest.main()
