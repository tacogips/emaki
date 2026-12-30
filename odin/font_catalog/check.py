"""Run every font_catalog and rich layout native check.

Run `python -B odin/font_catalog/check.py` from the repository root after
`mise run build:port-raven`. Each entry below gets its own private Raven run
directory, so no outer RAVEN_RUN_DIR is needed, and both always run. A failing
entry stops the run with its exit status.
"""
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

HERE = Path(__file__).resolve().parent
ENTRIES = ('catalog_check.py', 'native_check.py')


def main(execute=subprocess.run):
    for name in ENTRIES:
        result = execute([str(raven_home.raven()), 'builds', 'run', '--', sys.executable, '-B', str(HERE / name)])
        if result.returncode != 0:
            return result.returncode
    return 0


if __name__ == '__main__':
    sys.exit(main())
