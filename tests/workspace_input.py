"""Native Document callback failures through Gekko's installed selector."""
from pathlib import Path
import re
import sys

import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[1] / "scripts"))
import check_modes  # noqa: E402

REQUIRED = ("Init", "Service", "Draw", "Close")


def validate(name, stdout, stderr):
    success = name in ("offscreen", "resize")
    cancels = int(success or name == "withheld")
    released = 3 if name == "offscreen" else 1
    error = "None" if success else "Component"
    if stdout != f"WORKSPACE_INPUT_OK {name}\n".encode():
        raise ValueError(f"unexpected {name} outcome")
    lines = stderr.decode().splitlines()
    if len(lines) != (3 if success else 4) or not lines[0].endswith("Metal API Validation Enabled"):
        raise ValueError(f"unexpected diagnostics for {name}")
    if not re.fullmatch(
        rf"INPUT down=1 cancel={cancels} token=[1-9]\d* interval=[1-9]\d* "
        rf"observed=true settled=true error={error}", lines[1]
    ):
        raise ValueError(f"invalid callback sequence for {name}")
    counts = re.fullmatch(
        rf"INPUT closed=true cleanup=None released={released} "
        r"submitted=([1-9]\d*) finished=\1 failed=0", lines[-1]
    )
    if not counts:
        raise ValueError(f"unfinished Metal frames or cleanup failure for {name}")
    n = counts[1]
    if not success and lines[2].rstrip() != (
        'workspace Report{window_failure = "None", cleanup_failed = false, '
        f'submitted = {n}, finished = {n}, failed = 0, released = 1, first_err = "Component"}} None'
    ):
        raise ValueError(f"unexpected failure report for {name}")


def check(output):
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    for mode in check_modes.modes():
        directory = output / mode
        directory.mkdir(exist_ok=True)
        exe = directory / "input"
        silent.build(["odin", "build", "odin/workspace_host/input_fixture",
                      "-collection:emaki=odin", "-vet", "-o:" + mode, "-out:" + str(exe)], 600)
        for name in ("offscreen", "resize", "missing", "wrong", "withheld"):
            result = silent.run_direct([exe, name], 90)
            log = result.stdout + result.stderr
            (directory / (name + ".log")).write_bytes(log)
            (directory / (name + ".inert")).write_text(result.inert)
            print(mode, log.decode(errors="replace"), "exit", result.returncode, flush=True)
            silent.require_inert(result, REQUIRED, f"{mode} {name}")
            result.check_returncode()
            validate(name, result.stdout, result.stderr)
            for old, new in ((b"observed=true", b"observed=false"), (b"token=", b"token=0"),
                             (b"finished=", b"finished=0"), (b"failed=0", b"failed=1"),
                             (b"Metal API Validation Enabled", b"disabled")):
                try:
                    validate(name, result.stdout, result.stderr.replace(old, new))
                except ValueError:
                    continue
                raise AssertionError(f"{name} accepted altered {old!r}")
    print("WORKSPACE_INPUT_CHECKED")


if __name__ == "__main__":
    check(sys.argv[1])
