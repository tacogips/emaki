"""Materialize only the frozen media sources for the design and review nodes."""
from pathlib import Path
import subprocess

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

baseline = "6937479572a8e8fa83aecd514469fa73a44d409d"
root = Path(__file__).resolve().parents[3]
dest = (raven_home.output_dir() / 'media-reference')
files = {"rich/playback.rs": "emaki-core"}
for name in ("driver", "mod", "view", "tests", "ffmpeg_extra_tests"):
    files[f"kit/media/{name}.rs"] = "emaki-gpui"
for rel, crate in files.items():
    data = subprocess.check_output(["git", "show", f"{baseline}:crates/{crate}/src/{rel}"], cwd=root)
    path = dest / rel
    path.parent.mkdir(exist_ok=True, parents=True)
    if path.exists():
        if path.read_bytes() != data:
            raise SystemExit(f"Existing reference differs from {baseline}: {rel}")
    else:
        with path.open("xb") as out:
            out.write(data)
print(f"Verified {len(files)} reference files at {baseline}.")
