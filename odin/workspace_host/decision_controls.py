"""Mutate isolated copies of the real portable workspace decisions."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

CASES = {
    "stale_focus": ("i == before_focus", "true"),
    "wrong_visibility": ("!p.live || p.tier == 0 || n != 1", "!p.live || n != 1"),
    "early_release": ("debt(p) == 0 &&", "true &&"),
}


def assertion_line(name):
    source = Path(__file__).with_name("decision") / "controls_test.odin"
    lines = [i for i, line in enumerate(source.read_text().splitlines(), 1)
             if line.strip().startswith("testing.expect(") and line.endswith(f', "{name}")')]
    if len(lines) != 1:
        raise ValueError(f"expected one assertion for {name}, found {lines}")
    return lines[0]


LOCATIONS = {name: assertion_line(name) for name in CASES}


def matches_failure(line, expected):
    location = LOCATIONS[expected]
    return bool(re.search(rf"(?:\[|[/\\])controls_test\.odin:{location}:{expected}\(\)\]\s+{expected}\s*$", line))


def run(root, expected=None):
    label = expected or root.name
    exe = root / "runner"
    build = ["odin", "build", str(root / "odin/workspace_host/decision"), "-vet", "-build-mode:test",
             f"-out:{exe}"]
    commands = [build, [str(exe)]]
    log_path = root / "result.log"
    with log_path.open("w") as log_file:
        for command in commands:
            log_file.write(f"command: {command!r}\n")
            log_file.flush()
            result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=120)
            log_file.write(result.stdout)
            log_file.write(f"\nexit: {result.returncode}\n")
            log_file.flush()
            if command is build and result.returncode:
                raise RuntimeError(f"build failed; see {log_path}")
    log = result.stdout
    if not expected:
        if result.returncode or "[ERROR]" in log or "Finished 3 tests" not in log or "All tests were successful." not in log:
            raise RuntimeError(log)
    else:
        errors = [line for line in log.splitlines() if "[ERROR]" in line]
        if (result.returncode != 1 or len(errors) != 1 or
                not matches_failure(errors[0], expected) or
                not re.search(r"Finished 3 tests in .*\. 1 test failed\.", log)):
            raise RuntimeError(log)
    print(label, "verified")


def check(directory):
    for name, line in LOCATIONS.items():
        good = f"[ERROR] [controls_test.odin:{line}:{name}()] {name}"
        if not matches_failure(good, name) or matches_failure(good.replace("controls_test.odin", "unrelated_test.odin"), name):
            raise RuntimeError("failure location matcher rejected its control")
    base = Path(tempfile.mkdtemp(prefix="decision-controls.", dir=directory)).resolve()
    print("Decision control logs", base, flush=True)
    source = Path(__file__).resolve().parent / "decision"
    enabled = fault_controls.wanted("test:workspace-host", [
        (name, source / "protocol.odin", old) for name, (old, _) in CASES.items()
    ])
    pristine = (source / "protocol.odin").read_text()
    for label in (["baseline", *CASES, "restored"] if enabled else ["baseline"]):
        root = base / label
        package = root / "odin/workspace_host/decision"
        package.mkdir(parents=True)
        (root / "vendor").symlink_to(Path(__file__).resolve().parents[2] / "vendor")
        (root / "odin/controls").symlink_to(source.parents[1] / "controls", target_is_directory=True)
        for path in source.glob("*.odin"):
            if not path.name.endswith("_test.odin") or path.name == "controls_test.odin":
                shutil.copyfile(path, package / path.name)
        if label in CASES:
            old, new = CASES[label]
            if pristine.count(old) != 1:
                raise ValueError(f"ambiguous mutation for {label}")
            (package / "protocol.odin").write_text(pristine.replace(old, new))
        run(root, label if label in CASES else None)


if __name__ == "__main__":
    check(Path(sys.argv[1]))
