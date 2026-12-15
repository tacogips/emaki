"""Ask the pinned renderer to stage its pre-instancing reference."""
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
subprocess.run([sys.executable, "-B", root / "vendor/gekko/bench/atlas/prepare.py",
                root / ".raven/co-paint-base/atlas"], check=True)
