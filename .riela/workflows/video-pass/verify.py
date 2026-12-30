"""Execute all checks and validate only evidence created by this invocation."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate field " + key)
        result[key] = value
    return result


root = Path(__file__).resolve().parents[3]
os.chdir(root)
name = Path(__file__).parent.name
sys.path.insert(0, str(root / "scripts"))
from raven_workflow import prepare_storage
prepare_storage()
base = (raven_home.output_dir()).resolve(strict=True)
log = base / (name + "-check.log")
commands = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/video_pass/check.py']]
regression = ['mise', 'run', 'verify:video-region', ':::', 'test:rich-editor', ':::', 'test:rich-paint']
groups = set("lean vectors quint replay debug speed deps native mutations editor".split())
passed = False
with log.open("w") as out:
    try:
        for index, command in enumerate(commands):
            env = dict(os.environ, MISE_JOBS="1")
            if index == len(commands) - 1:
                home = subprocess.run([str(raven_home.raven()), "home"], env=env, capture_output=True,
                                      text=True, check=True, timeout=30).stdout.splitlines()
                if len(home) != 1 or not Path(home[0]).is_absolute() or Path(home[0]).resolve(strict=True) != base:
                    raise ValueError("Raven home changed during setup")
                evidence = Path(tempfile.mkdtemp(prefix=name + ".", dir=base))
                start = time.time_ns()
                env["EMAKI_VIDEO_PASS_EVIDENCE"] = str(evidence)
                print("evidence", evidence, file=out)
            print(command, file=out, flush=True)
            status = subprocess.run(command, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=8200).returncode
            print("exit", status, file=out, flush=True)
            if status:
                break
        else:
            manifest = evidence / "manifest.json"
            if manifest.is_symlink() or not manifest.is_file():
                raise ValueError("missing fresh manifest")
            meta = manifest.stat()
            if evidence.is_symlink() or meta.st_nlink != 1 or meta.st_mtime_ns < start:
                raise ValueError("aliased or old manifest")
            report = json.loads(manifest.read_text(), object_pairs_hook=unique)
            if report["complete"] is not True or report["failures"] != [] or report["skipped"] != []:
                raise ValueError("incomplete verification")
            stages = report["stages"]
            if not isinstance(stages, dict) or set(stages) != groups:
                raise ValueError("missing stage evidence")
            seen = {manifest.stat().st_ino}
            for key, relative in stages.items():
                if not isinstance(relative, str) or any(part in ("", ".", "..") for part in relative.split("/")):
                    raise ValueError("invalid evidence name")
                path = evidence
                for part in Path(relative).parts:
                    path /= part
                    if path.is_symlink():
                        raise ValueError("symlink in evidence path")
                if Path(relative).is_absolute() or not path.resolve().is_relative_to(evidence) or path.is_symlink() or not path.is_file():
                    raise ValueError("invalid path for " + key)
                info = path.stat()
                if info.st_nlink != 1 or not start <= info.st_mtime_ns <= meta.st_mtime_ns:
                    raise ValueError("aliased or stale log " + key)
                if not info.st_size or info.st_ino in seen:
                    raise ValueError("empty or duplicate evidence for " + key)
                seen.add(info.st_ino)
            # Do not spend a full native regression run on incomplete feature work.
            print(regression, file=out, flush=True)
            status = subprocess.run(regression, env=dict(os.environ, MISE_JOBS="1"),
                                    stdout=out, stderr=subprocess.STDOUT, timeout=8200).returncode
            print("exit", status, file=out, flush=True)
            passed = status == 0
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
        print(error, file=out)
print(json.dumps(dict(passed=passed, log=str(log))))
