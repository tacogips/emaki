"""Run real terminal gates. Only a fresh, fully executed suite may enter review."""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

GATES = {
    "test:terminal-core": ("1331 streams across 48037 splits", "consumer: ok"),
    "verify:terminal-core": ("Verified.lean", "Replayed 8 traces (terminal)", "Replayed 100 traces (terminal)",
                             "exact issued mismatch at submit step 7, restored"),
    "test:terminal-native": ("Metal API Validation Enabled", "EMPHASIS_WORK phase=rescale"),
    "verify:terminal-native": ("Lifetime.lean", "Replayed 14 traces (native)", "Replayed 100 traces (native)",
                               "exact started mismatch at start step 5, restored"),
    "verify:terminal-emphasis": ("verdict: pass", "manifest: "),
    "smoke:terminal-native": ("Metal API Validation Enabled", "Japanese IME edit applied",
                              "Hop is showing", "pointer drag and wheel verified",
                              "committed, settled frame", "smoke: success"),
    "verify:packages": ("Files with remaining native GPU references: 0", "odin/editor_scene"),
}


def validate(task, text, start):
    for marker in GATES[task]:
        if marker not in text:
            raise ValueError(f"{task} missing {marker}")
    if task == "verify:terminal-emphasis":
        matches = re.findall(r"^manifest: (.+)$", text, re.M)
        if len(matches) != 2 or matches[0] != matches[1]:
            raise ValueError("missing or inconsistent emphasis manifest")
        path = Path(matches[0])
        if (path.is_symlink() or path.resolve().parent.parent != Path(".raven").resolve()
                or path.stat().st_mtime_ns < start):
            raise ValueError("invalid emphasis manifest path or timestamp")
        report = json.loads(path.read_text())
        stages = {s["name"]: s for s in report["stages"]}
        if (report["verdict"] != "pass" or report["error"] is not None
                or report["checkout"] != str(Path.cwd()) or {c["id"] for c in report["facts"]["controls"]} != {
                    "ignore-italic", "lose-weight", "missing-invalidation",
                    "double-retirement", "warm-churn", "lean-drop-oblique"}
                or not {"test-check-parser", "test-view-none", "test-view-speed",
                        "control-lean-mutant", "control-lean-restored"} <= stages.keys()
                or stages["control-lean-mutant"]["exit"] == 0
                or stages["control-lean-restored"]["exit"] != 0):
            raise ValueError("incomplete emphasis verification")
        for stage in report["stages"]:
            log = Path(stage["log"])
            if (stage["status"] != "ok" or log.is_symlink() or not log.is_file()
                    or log.resolve().parent != path.parent.resolve() / "stages"
                    or not log.stat().st_size or log.stat().st_mtime_ns < start):
                raise ValueError(f"invalid stage {stage['name']}")
    if task.startswith("test:"):
        counts = [int(n) for n in re.findall(r"Finished (\d+) tests in .*?All tests were successful\.", text)]
        required = [56, 56] if task.endswith("core") else [28, 46, 17, 28, 46, 17, 30]
        if len(counts) != len(required) or any(a < b for a, b in zip(counts, required)):
            raise ValueError(f"{task} incomplete test counts {counts}")
    if task in ("verify:terminal-core", "verify:terminal-native"):
        if ("axiom audit ok:" not in text or text.count("leaks=0 bad_frees=0") < 2
                or text.count("No violation found") < 2 or "--backend=rust" not in text):
            raise ValueError(f"{task} missing Lean or Quint evidence")


def main():
    os.chdir(Path(__file__).resolve().parents[3])
    base = Path(".raven")
    base.mkdir(exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=base, prefix="terminal-parity."))
    index = base / "terminal-parity-check.log"
    passed = False
    with index.open("w") as out:
        try:
            for task in GATES:
                log = run / (task.replace(":", "-") + ".log")
                print(task, log, file=out, flush=True)
                start = time.time_ns()
                with log.open("x") as stream:
                    status = subprocess.run(["mise", "run", task], env=dict(os.environ, MISE_JOBS="1"),
                                            stdout=stream, stderr=subprocess.STDOUT, timeout=1200).returncode
                print("exit", status, file=out, flush=True)
                if status:
                    break
                validate(task, log.read_text(), start)
            else:
                passed = True
        except (ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired) as exc:
            print(exc, file=out)
    print(json.dumps(dict(passed=passed, log=str(index))))


if __name__ == "__main__":
    main()
