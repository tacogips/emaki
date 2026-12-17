"""Run real terminal gates. Only a fresh, fully executed suite may enter review."""
import hashlib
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
    **{f"verify:terminal-{domain}-replay": (
        f"{domain} varied distinct input sequences 100",
        f"Passed {domain} replay none", f"Passed {domain} replay speed",
    ) for domain in ("view", "host")},
    "verify:terminal-sensitivity": tuple(
        f"{file} clean=0 mutant=1 restored=0"
        for file in ("parity/Parity.lean", "view/rowcache.odin", "app/host.odin")
    ),
    "test": ("bin/raven verify", "tests/negative.py", "olean .raven/Grid.lean"),
}


def inputs():
    # Hash uncommitted sources too. A commit during verification is harmless
    # if the working files and checked-out submodule revisions are unchanged.
    files = {}
    for root in ("odin", "tests", "scripts", ".riela/workflows/terminal-parity"):
        for path in Path(root).rglob("*"):
            if path.is_symlink():
                files[str(path)] = "link " + os.readlink(path)
            elif path.is_file() and path.suffix != ".pyc":
                files[str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
    files["mise.toml"] = hashlib.sha256(Path("mise.toml").read_bytes()).hexdigest()
    for dep in ("vendor/gekko", "vendor/raven"):
        files[dep] = subprocess.check_output(
            ["git", "-C", dep, "rev-parse", "HEAD"], text=True).strip()
    return files


def check_inputs(original):
    current = inputs()
    changed = sorted(k for k in original.keys() | current.keys() if original.get(k) != current.get(k))
    if changed:
        raise ValueError("terminal verification inputs changed: " + ", ".join(changed))


def validate_vectors(text):
    for namespace, suite, count in [
        ("HopCells", "", 3072), ("Parity", "", 6561), ("Parity", "", 243),
        ("Parity", "tied-", 102), ("Parity", "revision-", 12), ("Parity", "row-", 4096),
    ]:
        for mode in ("none", "speed"):
            line = f"{namespace} {suite}{mode} matched {count} Lean decisions"
            if text.splitlines().count(line) != 1:
                raise ValueError(f"missing or repeated boundary comparison: {line}")


def validate(task, text, start):
    for marker in GATES[task]:
        if marker not in text:
            raise ValueError(f"{task} missing {marker}")
    if task.endswith(("-replay", "-sensitivity")):
        for line in GATES[task]:
            if text.splitlines().count(line) != 1:
                raise ValueError(f"{task} missing or duplicate evidence: {line}")
    if task == "verify:terminal-native":
        validate_vectors(text)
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


def validate_tracked(text):
    evidence = re.findall(r"^EMPTY_ROW_IMAGES created=(\d+) retired=(\d+) released=(\d+)$", text, re.M)
    if len(evidence) != 1 or text.count("EMPTY_ROW_IMAGES") != 1:
        raise ValueError("missing or duplicate empty-row observer evidence")
    created, retired, released = map(int, evidence[0])
    if not (created == released == 2 * retired and retired > 0):
        raise ValueError("incorrect empty-row image accounting")
    if ("Metal API Validation Enabled" not in text or "Memory tracking is enabled" not in text
            or len(re.findall(r"^Finished 1 test in .+? The test was successful\.$", text, re.M)) != 1):
        raise ValueError("incomplete tracked Metal test")


IMAGE_MODES = ("none", "speed")
IMAGE_TIMEOUT = 1200


def task_timeout(task):
    return 43200 if task == "test" else 7200 if task.endswith(("-replay", "-sensitivity")) else 1200


def tracked_images(run, index):
    for mode in IMAGE_MODES:
        log = run / f"tracked-images-{mode}.log"
        cmd = ["mise", "exec", "--", "odin", "test", "odin/terminal/view", "-vet", f"-o:{mode}",
               "-define:TERMINAL_TRACK_IMAGES=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_NAMES=terminal_view.gpu_empty_row_work_counts",
               f"-out:{run}/tracked-images-{mode}"]
        print("tracked-images", mode, log, file=index, flush=True)
        with log.open("x") as stream:
            print(cmd, file=stream, flush=True)
            status = subprocess.run(cmd, env=dict(os.environ, MTL_DEBUG_LAYER="1", MISE_JOBS="1"),
                                    stdout=stream, stderr=subprocess.STDOUT, timeout=IMAGE_TIMEOUT).returncode
        print("exit", status, file=index, flush=True)
        if status:
            raise ValueError(f"tracked images {mode} failed with {status}")
        validate_tracked(log.read_text())


def main():
    os.chdir(Path(__file__).resolve().parents[3])
    base = Path(".raven")
    base.mkdir(exist_ok=True)
    run = Path(tempfile.mkdtemp(dir=base, prefix="terminal-parity."))
    index = base / "terminal-parity-check.log"
    passed = False
    with index.open("w") as out:
        try:
            original = inputs()
            (run / "inputs.json").write_text(json.dumps(original, sort_keys=True))
            for task in GATES:
                log = run / (task.replace(":", "-") + ".log")
                print(task, log, file=out, flush=True)
                start = time.time_ns()
                timeout = task_timeout(task)
                with log.open("x") as stream:
                    status = subprocess.run(["mise", "run", task], env=dict(os.environ, MISE_JOBS="1"),
                                            stdout=stream, stderr=subprocess.STDOUT, timeout=timeout).returncode
                print("exit", status, file=out, flush=True)
                if status:
                    break
                validate(task, log.read_text(), start)
                if task == "test:terminal-native":
                    tracked_images(run, out)
                check_inputs(original)
            else:
                passed = True
        except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
            print(exc, file=out)
    print(json.dumps(dict(passed=passed, log=str(index))))


if __name__ == "__main__":
    main()
