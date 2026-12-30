"""Execute all checks and validate only evidence created by this invocation."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import sys

root = Path(__file__).resolve().parents[3]
os.chdir(root)
name = Path(__file__).parent.name
sys.path.insert(0, str(root / "scripts"))
from raven_workflow import prepare_raven
import check_modes

try:
    base, build_output = prepare_raven(6500)
except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
    print(json.dumps(dict(passed=False, error=str(error))))
    raise SystemExit(0)
log = base / (name + "-check.log")
commands = [['mise', 'exec', '--', 'python', '-B', 'tests/reading_session/check.py']]
regression = ['mise', 'run', 'test:rich-editor', ':::', 'verify:packages']
groups = set("lean vectors quint replay debug speed consumer native mutations".split())
if not check_modes.release():
    groups.discard("speed")
skipped = [] if check_modes.controls() else ["mutations"]
groups.difference_update(skipped)
passed = False
with log.open("w") as out:
    print("mise run build:port-raven", build_output, "exit 0", sep="\n", file=out)
    try:
        for index, command in enumerate(commands):
            env = dict(os.environ, MISE_JOBS="1")
            if index == len(commands) - 1:
                evidence = Path(tempfile.mkdtemp(prefix=name + ".", dir=base))
                env["READING_SESSION_EVIDENCE"] = str(evidence)
                print("evidence", evidence, file=out)
            print(command, file=out, flush=True)
            status = subprocess.run(command, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=6500).returncode
            print("exit", status, file=out, flush=True)
            if status:
                break
        else:
            manifest = evidence / "manifest.json"
            if manifest.is_symlink() or not manifest.is_file():
                raise ValueError("missing fresh manifest")
            report = json.loads(manifest.read_text())
            if report["complete"] is not True or report["failures"] != [] or report["skipped"] != skipped:
                raise ValueError("incomplete verification")
            stages = report["stages"]
            if not isinstance(stages, dict) or set(stages) != groups:
                raise ValueError("missing stage evidence")
            seen = {manifest.stat().st_ino}
            for key, relative in stages.items():
                path = evidence / relative
                if Path(relative).is_absolute() or not path.resolve().is_relative_to(evidence) or path.is_symlink() or not path.is_file():
                    raise ValueError("invalid path for " + key)
                info = path.stat()
                if not info.st_size or info.st_ino in seen:
                    raise ValueError("empty or duplicate evidence for " + key)
                seen.add(info.st_ino)
            # Do not spend a full native regression run on incomplete feature work.
            print(regression, file=out, flush=True)
            status = subprocess.run(regression, env=dict(os.environ, MISE_JOBS="1"),
                                    stdout=out, stderr=subprocess.STDOUT, timeout=6500).returncode
            print("exit", status, file=out, flush=True)
            passed = status == 0
    except (OSError, ValueError, TypeError, KeyError, subprocess.TimeoutExpired) as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
