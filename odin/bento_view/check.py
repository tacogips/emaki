"""Run from the project root with the pinned Raven executable already built."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import raven_home
import check_modes  # noqa: E402

package = Path("odin/bento_view")
model = package / "view.qnt"
raven = str(raven_home.raven())
out = Path(tempfile.mkdtemp(prefix="bento-view.", dir=raven_home.output_dir()))
print("Artifacts", out, flush=True)


def run(*args, **env):
    print("$", *args, flush=True)
    subprocess.run(args, check=True, env={**os.environ, **env})


def bump(state, field):
    value = state[field]
    if isinstance(value, bool):
        state[field] = not value
    else:
        value["#bigint"] = str(int(value["#bigint"]) + 1)


def reject(runner, trace, label, expect=None):
    """The replay driver must exit nonzero on a corrupted trace, naming the field."""
    path = out / f"tamper-{label}.json"
    path.write_text(json.dumps(trace))
    result = subprocess.run([runner, path], text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    if result.returncode != 1 or (expect and expect not in result.stdout):
        raise SystemExit(f"Missing rejection for {label}\n{result.stdout}")
    print("Rejected", label, flush=True)


def load(case):
    return json.loads((out / f"{case}Test.itf.json").read_text())


def check_mutations(runner):
    # The original traces have already passed. Reject each corrupted observation
    # at its named field, including attempts to disable hover comparisons.
    for case, group, field in [
        ("wheelRetarget", "rt", "hov"), ("wheelRetarget", "rt", "hovk"),
        ("blurRetarget", "rt", "ptr"), ("hideClamp", "rt", "maxs"),
        ("capture", "rt", "ordk"), ("lifetime", "lf", "ret"),
    ]:
        trace = load(case)
        bump(trace["states"][-1]["st"][group], field)
        reject(runner, trace, field, f"field st.{group}.{field}:")
    # Other observation records of the final state.
    trace = load("capture")
    trace["states"][-1]["cons"] = not trace["states"][-1]["cons"]
    reject(runner, trace, "cons", "field cons:")
    trace = load("capture")
    bump(trace["states"][-1], "stat")
    reject(runner, trace, "stat", "field stat:")
    # Initial and intermediate states must be compared as well, not only the last one.
    trace = load("capture")
    bump(trace["states"][0]["st"]["rt"], "off")
    reject(runner, trace, "initial-off")
    trace = load("wheelRetarget")
    middle = len(trace["states"]) // 2
    trace["states"][middle]["st"]["rt"]["hovk"] = not trace["states"][middle]["st"]["rt"]["hovk"]
    reject(runner, trace, "middle-hovk", "field st.rt.hovk:")
    # A recorded effect list must match exactly: drop one from the first step that has any.
    for case in ("capture", "keyboard", "visibility"):
        trace = load(case)
        for state in trace["states"][1:]:
            if state["effs"]:
                state["effs"] = state["effs"][:-1]
                reject(runner, trace, f"effs-{case}", "effs")
                break
        else:
            continue
        break
    else:
        raise SystemExit("No trace records an effect to tamper")
    # An unknown extra state field is not canonical.
    trace = load("capture")
    trace["states"][-1]["st"]["rt"]["extra"] = {"#bigint": "1"}
    reject(runner, trace, "extra-field")


def check_linkage(binary, forbidden):
    """Linked libraries are system only; forbidden frameworks must not appear."""
    text = subprocess.run(["otool", "-L", binary], check=True, text=True,
                          stdout=subprocess.PIPE).stdout
    print(text, flush=True)
    for line in text.splitlines()[1:]:
        lib = line.strip().split(" ")[0]
        if not (lib.startswith("/usr/lib/") or lib.startswith("/System/Library/")):
            raise SystemExit(f"Non-system library in {binary}: {lib}")
        for name in forbidden:
            if name in lib:
                raise SystemExit(f"{binary} links forbidden {name}: {lib}")


def verify():
    run(sys.executable, "-B", "tests/gekko_boundary.py")
    deps = ".agents/skills/odin-package-design/scripts/deps.py"
    # Of Gekko the interaction code uses only packages with no native dependencies.
    portable_packages = ("color", "popup", "ui")
    portable = [option for name in portable_packages for option in ("--require", f"vendor/gekko/{name}")]
    for path in sorted(Path("vendor/gekko").iterdir()):
        if any(path.glob("*.odin")) and path.name not in portable_packages:
            portable += ["--forbid", path]
    run(sys.executable, deps, package / "interaction", "--require", "odin/bento_grid",
        "--forbid-tests-under", "odin", *portable, "--forbid", "vendor/raven")
    run(sys.executable, deps, package / "replay", "--require", package / "interaction",
        *portable, "--forbid-tests-under", "odin")
    run(sys.executable, deps, package, "--require", "odin/sprite_cache", "--require", "vendor/gekko/shapes",
        "--require", "vendor/gekko/gpu",
        "--forbid", "vendor/gekko/window", "--forbid", "vendor/raven",
        "--forbid-tests-under", "odin/bento_view")
    run(sys.executable, deps, package / "example", "--require", "vendor/gekko/window",
        "--require", package / "interaction", "--forbid-tests-under", "odin")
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
    check_linkage(runner, ("Metal.framework", "AppKit.framework", "QuartzCore.framework",
                           "CoreText.framework"))
    check_mutations(runner)
    run(raven, "quint", "test", model, "safe", "100", "60", "12345",
        RAVEN_RUNNER=str(package / "replay"))
    run("quint", "run", model, "--backend", "rust", "--invariant=safe",
        "--max-samples=1000", "--max-steps=60", "--seed=12345", "--verbosity=1")
    for mode in check_modes.modes():
        for sub in (".", "interaction", "tests/consumer", "tests/render_consumer", "example",
                    "replay"):
            name = Path(sub).name or "painter"
            run("odin", "test", package / sub, "-vet", f"-o:{mode}",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                f"-out:{out}/{name}-{mode}", MTL_DEBUG_LAYER="1")
    run("odin", "build", package / "example", "-vet", "-o:" + check_modes.product(), f"-out:{out}/bento")
    check_linkage(out / "bento", ())
    formal_part.proved(package / "proofs/View.lean")


if __name__ == "__main__":
    verify()
