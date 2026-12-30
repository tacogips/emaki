import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

from raven_workflow import prepare_storage

root = Path(__file__).resolve().parents[3]
os.chdir(root)
sys.path.insert(0, str(root / "tests"))
import gpu_boundary

areas = ['odin/diagram_view', 'odin/diagram_window']
commands = [['mise', 'run', 'test:diagram-view'], ['mise', 'run', 'test:diagram-window'], ['odin', 'build', 'odin/diagram_view/bench_interleave', '-vet', '-o:speed', '-out:' + str((raven_home.output_dir() / 'diagram-fixture-bench'))], [str((raven_home.output_dir() / 'diagram-fixture-bench')), '--warmup', '1', '--pairs', '2']]
log = (raven_home.output_dir() / 'diagram-fixtures-check.log')
prepare_storage()
passed = False
with log.open("w") as out, tempfile.TemporaryDirectory(dir=raven_home.output_dir()) as temp:
    try:
        for area in areas:
            if area.startswith("odin/"):
                commands.append(["odin", "test", area, "-vet", "-o:speed",
                                 "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                                 "-out:" + temp + "/" + Path(area).name])
        for cmd in commands:
            debug = "0" if cmd[-1] == "diag" else "1"
            argv = cmd if cmd[0] == "mise" else ["mise", "exec", "--", *cmd]
            print("$", *argv, file=out, flush=True)
            rc = subprocess.run(argv, env=dict(os.environ, MTL_DEBUG_LAYER=debug, MISE_JOBS="1"),
                                stdout=out, stderr=subprocess.STDOUT).returncode
            print("exit", rc, file=out, flush=True)
            if rc:
                break
        else:
            bad = [p for p, _ in gpu_boundary.references()
                   if any(p.startswith(a + "/") for a in areas)]
            print("Remaining native references", bad, file=out)
            passed = not bad
    except OSError as exc:
        print(exc, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
