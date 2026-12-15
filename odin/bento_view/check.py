"""Run from the project root with the pinned Raven executable already built."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

package = Path("odin/bento_view")
model = package / "view.qnt"
raven = ".raven/raven"
out = Path(tempfile.mkdtemp(prefix="bento-view.", dir=".raven"))
print("Artifacts", out, flush=True)


def run(*args, **env):
    print("$", *args, flush=True)
    subprocess.run(args, check=True, env={**os.environ, **env})


def check_mutations(runner):
    # The original traces have already passed. Reject each corrupted observation
    # at its named field, including attempts to disable hover comparisons.
    for case, group, field in [
        ("wheelRetarget", "rt", "hov"), ("wheelRetarget", "rt", "hovk"),
        ("blurRetarget", "rt", "ptr"), ("hideClamp", "rt", "maxs"),
        ("capture", "rt", "ordk"), ("lifetime", "lf", "ret"),
    ]:
        trace = json.loads((out / f"{case}Test.itf.json").read_text())
        state = trace["states"][-1]["st"][group]
        value = state[field]
        if isinstance(value, bool):
            state[field] = not value
        else:
            value["#bigint"] = str(int(value["#bigint"]) + 1)
        path = out / f"tamper-{field}.json"
        path.write_text(json.dumps(trace))
        result = subprocess.run([runner, path], text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)
        if result.returncode != 1 or f"field st.{group}.{field}:" not in result.stdout:
            raise SystemExit(f"Missing rejection for {field}\n{result.stdout}")
        print("Rejected", field, flush=True)


def verify():
    deps = ".agents/skills/odin-package-design/scripts/deps.py"
    run(sys.executable, deps, package / "interaction", "--require", "odin/bento_grid",
        "--forbid", "vendor/gekko", "--forbid", "vendor/raven")
    run(sys.executable, deps, package / "replay", "--require", package / "interaction",
        "--forbid", "vendor/gekko")
    run(sys.executable, deps, package, "--require", "vendor/gekko/metal",
        "--forbid", "vendor/gekko/window", "--forbid", "vendor/raven")
    run(sys.executable, deps, package / "example", "--require", "vendor/gekko/window",
        "--require", package / "interaction")
    run("odin", "check", package, "-no-entry-point", "-vet")
    run(raven, "quint", "check", model)
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", "--seed=12345",
        "--out-itf", out / "{test}.itf.json")
    required = ("wheelRetarget blurRetarget hideClamp capture keyboard visibility visibilityDrag "
                "clipping clippingMid failure failureGpu stale lifetime").split()
    traces = sorted(out.glob("*Test.itf.json"))
    for case in required:
        if out / f"{case}Test.itf.json" not in traces:
            raise SystemExit(f"No trace for {case}")
    runner = out / "replay"
    run("odin", "build", package / "replay", "-vet", "-vet-packages:main", f"-out:{runner}")
    run(runner, *traces)
    check_mutations(runner)
    run(raven, "quint", "test", model, "safe", "100", "60", "12345",
        RAVEN_RUNNER=str(package / "replay"))
    run("quint", "run", model, "--backend", "rust", "--invariant=safe",
        "--max-samples=1000", "--max-steps=60", "--seed=12345", "--verbosity=1")
    for mode in ("none", "speed"):
        for sub in ("interaction", "tests/consumer", "tests/render_consumer", "replay"):
            run("odin", "test", package / sub, "-vet", f"-o:{mode}",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                f"-out:{out}/{Path(sub).name}-{mode}", MTL_DEBUG_LAYER="1")
    run("odin", "build", package / "example", "-vet", "-o:speed", f"-out:{out}/bento")
    run(raven, "lean", "prove", package / "proofs/View.lean")


if __name__ == "__main__":
    verify()
