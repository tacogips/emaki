"""Ask the pinned renderer to stage its pre-instancing reference."""
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

root = Path(__file__).resolve().parents[2]
subprocess.run([sys.executable, "-B", root / "vendor/gekko/bench/atlas/prepare.py",
                (raven_home.output_dir() / 'co-paint-base/atlas')], check=True)
