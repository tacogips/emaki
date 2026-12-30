from pathlib import Path
import sys
import json
import os
import subprocess
from evidence import audit, snapshot, unchanged

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes
import raven_home

from raven_workflow import prepare_storage

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
prepare_storage()
log = (raven_home.output_dir() / 'document-host-workflow.log')
commands = [['run', 'build:port-raven'], ['exec', '--', 'python', '-B', 'odin/document_host/check.py']]
passed = False
base = log.parent.resolve()
previous = set(base.glob("document-host-*"))
with log.open("w") as out:
    try:
        inputs = snapshot(root)
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            offset = out.tell()
            result = subprocess.run(["mise", *command], stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1"))
            end = out.tell()
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
        else:
            audit(base, previous, log.read_bytes()[offset:end].decode(),
                  modes=check_modes.modes(), controls=check_modes.controls())
            unchanged(inputs, snapshot(root))
            passed = True
    except (OSError, ValueError) as error:
        print(error, "See .riela/workflows/document-host/README.md for the required manifest.", file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
