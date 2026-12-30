from pathlib import Path
import sys
import json
import os
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import prepare_storage

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
prepare_storage()
log = Path(".raven/port-check.log")
commands = [['run', 'build:port-raven'], ['exec', '--', 'odin', 'test', 'odin/bento_view/interaction', '-vet', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:.raven/loop-interaction'], ['exec', '--', 'python', '-B', 'odin/bento_view/check.py']]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            result = subprocess.run(["mise", *command], stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1"))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
        else:
            passed = True
    except OSError as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
