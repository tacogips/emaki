from pathlib import Path
import json
import os
import subprocess
import sys
from evidence import audit

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
# Prepare storage before opening the workflow log on a fresh checkout.
subprocess.run(["mise", "run", "builds:prepare"], check=True, stdout=sys.stderr)
log = Path(".raven/document-host-workflow.log")
commands = [['run', 'build:port-raven'], ['exec', '--', 'python', '-B', 'odin/document_host/check.py']]
passed = False
base = log.parent.resolve()
previous = set(base.glob("document-host-*"))
with log.open("w") as out:
    try:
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
            audit(base, previous, log.read_bytes()[offset:end].decode())
            passed = True
    except (OSError, ValueError) as error:
        print(error, "See .riela/workflows/document-host/README.md for the required manifest.", file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
