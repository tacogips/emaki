"""Confirm the production build enforces each ownership precondition."""
from pathlib import Path
import resource
import subprocess

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
binary = (raven_home.output_dir() / 'heightmap-guards')
subprocess.run(["odin", "build", "tests/heightmap_guards",
                "-disable-assert", f"-out:{binary}"], check=True)
for case, message in {
    "zero": "Invalid line height",
    "nan": "Invalid line height",
    "reinit": "heightmap already initialized",
    "self": "cannot clone heightmap onto itself",
    "occupied": "already initialized",
}.items():
    result = subprocess.run([binary, case], capture_output=True, text=True, timeout=10)
    if result.returncode == 0 or message not in result.stderr:
        raise SystemExit(f"{case} failed to enforce {message!r}: {result}")
    print(f"{case} rejected as expected")
