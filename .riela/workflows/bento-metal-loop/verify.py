from pathlib import Path
import sys
import fcntl
import json
import os
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

from raven_workflow import prepare_storage

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
prepare_storage()
Path.home().joinpath(".builds/odin").mkdir(parents=True, exist_ok=True)
log = (raven_home.output_dir() / 'port-check.log')
commands = [['run', 'build:port-raven'], ['exec', '--', 'odin', 'test', 'odin/bento_view/interaction', '-vet', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:' + str((raven_home.output_dir() / 'loop-interaction'))], ['exec', '--', 'python', '-B', 'odin/bento_view/check.py']]
passed = False
with log.open("w") as out:
    try:
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            # Apalache uses a fixed local port shared by the two app suites.
            with Path.home().joinpath(".builds/odin/.riela-quint.lock").open("a") as lock:
                if command == ["run", "test"]:
                    fcntl.flock(lock, fcntl.LOCK_EX)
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
