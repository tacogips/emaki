"""Replay one Raven corpus through two separately linked production adapters."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from odin_paths import build_dir


def check(bukko, nodetto, out, env):
    def run(*args, **kwargs):
        return subprocess.run(args, check=True, cwd=ROOT, text=True, env=env, **kwargs)

    value = os.environ.get("RAVEN_TRACE_DIR", "")
    corpus = Path(value)
    if not value or not corpus.is_absolute() or not corpus.is_dir():
        raise RuntimeError("invalid camera trace directory")
    traces = sorted(corpus.glob("*.itf.json"))
    if len(traces) != 100:
        raise RuntimeError("unexpected camera trace count")
    directed = out / "limitsTest.itf.json"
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


def main():
    argv = sys.argv[1:]
    if len(argv) == 4 and argv[0] == "--raven-replay-callback":
        check(Path(argv[1]), Path(argv[2]), Path(argv[3]), os.environ.copy())
    elif len(argv) == 3 and argv[0] == "--raven-camera-probe":
        bukko, nodetto = argv[1:]
        out = Path(os.environ["RAVEN_RUN_DIR"])
        model = "odin/diagram/camera.qnt"
        subprocess.run(["quint", "test", model, "--backend", "rust", "--seed=12345",
                        "--out-itf", out / "{test}.itf.json"], check=True, cwd=ROOT)
        subprocess.run([raven_home.raven(), "quint", "test", model, "safe", "100", "60", "12345",
                        "--after-replay", sys.executable, "-B", str(Path(__file__).resolve()),
                        "--raven-replay-callback", bukko, nodetto, str(out)], check=True, cwd=ROOT,
                       env=dict(os.environ, RAVEN_RUNNER="odin/diagram/camera_replay"))
    else:
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--bukko", type=Path, required=True)
        parser.add_argument("--nodetto", type=Path, required=True)
        args = parser.parse_args()
        bukko = args.bukko.resolve(strict=True)
        nodetto = args.nodetto.resolve(strict=True)
        with tempfile.TemporaryDirectory(dir=build_dir(ROOT), prefix="run.") as scratch:
            subprocess.run([raven_home.raven(), "builds", "run", "--", sys.executable, "-B",
                            str(Path(__file__).resolve()), "--raven-camera-probe", str(bukko), str(nodetto)],
                           check=True, cwd=ROOT, env=dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch))


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode if exc.returncode >= 0 else 128 - exc.returncode)
