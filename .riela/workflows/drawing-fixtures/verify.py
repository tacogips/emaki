import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
os.chdir(root)
sys.path.insert(0, str(root / "tests"))
import gpu_boundary

areas = ['odin/drawing_view', 'odin/drawing_window', 'tests/drawing_roundtrip']
commands = [['mise', 'run', 'test:drawing-view'], ['mise', 'run', 'test:drawing-window'], ['odin', 'build', 'odin/drawing_view/bench_interleave', '-vet', '-o:speed', '-out:.raven/drawing-fixture-bench'], ['.raven/drawing-fixture-bench', '--mode', 'verify', '--warmup', '1', '--pairs', '2', '--scroll-cycles', '1']]
log = Path(".raven/drawing-fixtures-check.log")
log.parent.mkdir(exist_ok=True)
passed = False
with log.open("w") as out, tempfile.TemporaryDirectory(dir=".raven") as temp:
    try:
        for area in areas:
            if area == "odin/drawing_window":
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
