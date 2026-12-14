"""Rebuild the pre-instancing reference without depending on a local Git index."""
from hashlib import sha256
from pathlib import Path
from shutil import copytree, ignore_patterns
from subprocess import run
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DEST = ROOT / ".raven/co-paint-base/rich_paint"
EXPECTED = {'atlas.metal': 'd7bae31f7004e0f1614015b0fa60f1be343a81b115c5b483fefd3e7ab9456fbc', 'encode.odin': '3dd89c9d6251af511c397bd25e58a1bd588142875de6c07465bb5c58928df01b'}


def verify(root):
    for name, digest in EXPECTED.items():
        if sha256((root / name).read_bytes()).hexdigest() != digest:
            raise ValueError(f"Unexpected reference file {root / name}")


if __name__ == "__main__":
    DEST.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=DEST.parent) as tmp:
        tree = Path(tmp) / "rich_paint"
        copytree(ROOT / "odin/rich_paint", tree, ignore=ignore_patterns("instancing_test.odin"))
        run(["patch", "-f", "-p3", "-i", HERE / "baseline.patch"], cwd=tree, check=True)
        verify(tree)
        if DEST.exists():
            verify(DEST)
            for file in tree.rglob("*"):
                if file.suffix in (".odin", ".metal") and file.read_bytes() != (DEST / file.relative_to(tree)).read_bytes():
                    raise ValueError(f"Stale reference under {DEST}. Move it aside before rebuilding.")
        else:
            tree.rename(DEST)
