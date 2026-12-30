"""Require a named divergence from a single isolated edit, bracketed by green controls."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import raven_home
def raven_output():
    return raven_home.output_dir(ROOT)

SOURCE = ROOT / "odin/video_pass/decisions"
# Each trace starts with step zero. The first divergence must be at the
# actual decision, not at decode, compilation, an earlier event or teardown.
CASES = (
    ("show_after_submit", "publication", "s.damage_generation != s.current_damage_generation",
     "false", 7, "publish", "publish", "false", "true"),
    ("ready_skip", "ownership", "return issued", "return issued || ok",
     3, "draw", "entry[0].phase", "1", "2"),
    ("transfer_failed_pending", "ownership", "if !terminal {return .Wait}",
     "if !terminal && s.phase == .Submitted_No_Token {return .Abort}\n\tif !terminal {return .Wait}",
     6, "submit", "abortFrame", "false", "true"),
    ("substitute_command", "ownership", "expected != 0 && expected == supplied",
     "expected != 0", 3, "authorize", "allowCommit", "false", "true"),
)


def verify(traces):
    if not fault_controls.wanted("test:video-pass", [(name, SOURCE / f"{file}.odin", old) for name, file, old, *_ in CASES]):
        return
    traces = traces.resolve(strict=True)
    if raven_output() not in traces.parents:
        raise ValueError("expected traces below the Raven output directory")
    with tempfile.TemporaryDirectory(dir=traces) as tmp:
        base = Path(tmp)
        stage = base / "odin/video_pass/decisions"
        stage.mkdir(parents=True)
        (base / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        for path in SOURCE.glob("*.odin"):
            if not path.name.endswith("_test.odin"):
                shutil.copyfile(path, stage / path.name)
        shutil.copytree(SOURCE / "ownership_replay", stage / "ownership_replay")

        def run(label, trace, expected=None):
            exe = base / label
            subprocess.run(["odin", "build", stage / "ownership_replay", "-vet",
                            "-vet-packages:main", "-out:" + str(exe)], check=True, timeout=180)
            result = subprocess.run([exe, trace], capture_output=True, text=True, timeout=30)
            lines = (result.stdout + result.stderr).splitlines()
            print(label, result.returncode, *lines, sep="\n", flush=True)
            if expected is None:
                if result.returncode or lines != ["Replayed 1 traces (video_ownership) leaks=0 bad_frees=0"]:
                    raise RuntimeError("bad control " + label)
            elif result.returncode != 1 or lines[:1] != [expected[0]] or expected[1] not in lines:
                raise RuntimeError("unrelated failure or surviving mutant " + label)

        for name, file, old, new, step, action, field, before, after in CASES:
            trace = traces / (name + "_run.itf.json")
            target = stage / (file + ".odin")
            text = target.read_text()
            if text.count(old) != 1:
                raise ValueError("mutation target drift " + name)
            run(name + "-baseline", trace)
            try:
                target.write_text(text.replace(old, new))
                run(name, trace, (f"{trace} step {step} action {action} kind STATE_MISMATCH",
                                  f"  field {field}: expected {before} actual {after}"))
            finally:
                target.write_text(text)
            if target.read_bytes() != (SOURCE / target.name).read_bytes():
                raise RuntimeError("source drift " + name)
            run(name + "-restored", trace)


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
