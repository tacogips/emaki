"""Require the seeded model run to exercise the real input lifecycle."""
from pathlib import Path
import os
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home


def main():
    if sys.argv[1:] == ["--raven-replay-callback"]:
        value = os.environ.get("RAVEN_TRACE_DIR", "")
        traces = Path(value)
        if not value or not traces.is_absolute() or not traces.is_dir() or len(list(traces.glob("*.itf.json"))) != 100:
            raise RuntimeError("unexpected input trace corpus")
        subprocess.run([sys.executable, "-I", "odin/drawing_input/coverage.py", traces], check=True)
    else:
        subprocess.run([str(raven_home.raven()), "quint", "test", "odin/drawing_input/input.qnt",
                        "safe", "100", "60", "12345", "--after-replay", sys.executable,
                        "-B", str(Path(__file__).resolve()), "--raven-replay-callback"],
                       env=dict(os.environ, RAVEN_RUNNER="odin/drawing_input/replay"), check=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode if exc.returncode >= 0 else 128 - exc.returncode)
