"""Execute gates serially, with a fresh log for each Riela attempt."""
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

from raven_workflow import prepare_storage

prepare_storage()
fd, name = tempfile.mkstemp(prefix="terminal-emphasis-workflow-", suffix=".log", dir=raven_home.output_dir())
log = Path(name)
commands = [
    ["run", "build:port-raven"],
    ["exec", "--", "python", "-B", "odin/terminal/emphasis/check.py"],
    ["run", "test:terminal-native"],
    ["run", "verify:terminal-native"],
    ["run", "verify:packages"],
]
passed = False
with os.fdopen(fd, "w") as out:
    try:
        for args in commands:
            print("$ mise", *args, file=out, flush=True)
            result = subprocess.run(["mise", *args], stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1", MTL_DEBUG_LAYER="1"))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
        else:
            passed = True
    except OSError as exc:
        print(exc, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
