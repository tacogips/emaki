from pathlib import Path
import sys
import json
import os
import subprocess
import tempfile
from evidence import GROUPS, audit

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes
import raven_home

from raven_workflow import prepare_storage

# The CLI runs command nodes from the project root. Never read a prior verdict.
root = Path(__file__).resolve().parents[3]
os.chdir(root)
prepare_storage()
log = (raven_home.output_dir() / 'markup-cache-workflow.log')
commands = [['run', 'build:port-raven'], ['exec', '--', 'python', '-B', 'odin/markup_cache/check.py']]
passed = False
directory = Path(tempfile.mkdtemp(dir=log.parent, prefix="cache-evidence.")).resolve()
with log.open("w") as out:
    try:
        for command in commands:
            print("$ mise", *command, file=out, flush=True)
            result = subprocess.run(["mise", *command], stdout=out, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, MISE_JOBS="1", EMAKI_CACHE_EVIDENCE=str(directory)))
            print("exit", result.returncode, file=out, flush=True)
            if result.returncode:
                break
        else:
            out.flush()
            audit(directory, log.read_text(), release=check_modes.release(), controls=check_modes.controls())
            passed = True
    except (OSError, ValueError) as error:
        print(error, directory, file=out)
        print("Required evidence groups:", *GROUPS, file=out)
        print("See .riela/workflows/markup-cache/README.md for the check.py output contract.", file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
