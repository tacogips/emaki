"""Replay one Raven corpus through two separately linked production adapters."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from odin_paths import build_dir


def check(bukko, nodetto, env):
    def run(*args, **kwargs):
        return subprocess.run(args, check=True, cwd=ROOT, text=True, env=env, **kwargs)

    raven = ROOT / ".raven/raven"
    home = Path(run(raven, "home", capture_output=True).stdout.strip()).resolve(strict=True)
    out = Path(tempfile.mkdtemp(dir=home, prefix="camera-consumers."))
    model = "odin/diagram/camera.qnt"
    run("quint", "test", model, "--backend", "rust", "--seed=12345",
        "--out-itf", out / "{test}.itf.json")
    directed = out / "limitsTest.itf.json"
    env["RAVEN_RUNNER"] = "odin/diagram/camera_replay"
    result = run(raven, "quint", "test", model, "safe", "100", "60", "12345",
                 stdout=subprocess.PIPE)
    print(result.stdout, end="")
    match = re.search(r"^ITF directory (.+) \(seed 12345\)$", result.stdout, re.M)
    if not match:
        raise RuntimeError("Raven did not identify the generated traces")
    corpus = (ROOT / match[1]).resolve(strict=True)
    traces = sorted(corpus.glob("*.itf.json"))
    if not corpus.is_relative_to(home) or len(traces) != 100:
        raise RuntimeError("unexpected camera trace location or count")
    for name, checkout, field in (("bukko", bukko, "bx"), ("nodetto", nodetto, "ny")):
        binary = out / name
        run("odin", "build", HERE / name, "-vet", f"-collection:app={checkout}", f"-out:{binary}")
        run(binary, directed, *traces)
        data = json.loads(directed.read_bytes())
        cell = data["states"][1][field]
        cell["#bigint"] = str(int(cell["#bigint"]) + 1)
        wrong = out / f"wrong-{name}.itf.json"
        wrong.write_text(json.dumps(data))
        bad = subprocess.run([binary, wrong], cwd=ROOT, env=env, text=True, capture_output=True)
        if bad.returncode != 1 or "step 1 action zoom expected" not in bad.stderr:
            raise RuntimeError(f"wrong rejection for {name}: {bad.stderr}")
        print(name, "rejected the modified anchor at step 1")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bukko", type=Path, required=True)
    parser.add_argument("--nodetto", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=build_dir(ROOT), prefix="run.") as scratch:
        check(args.bukko.resolve(strict=True), args.nodetto.resolve(strict=True),
              dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch))
