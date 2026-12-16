"""Verify that one localized defect breaks only its intended assertion."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

work = Path(tempfile.mkdtemp(dir=".raven", prefix="terminal-controls.")).resolve()
print(work, flush=True)
shutil.copytree("odin", work / "odin", symlinks=True, ignore=shutil.ignore_patterns(".raven", ".git"))
shutil.copytree("lean-odin", work / "lean-odin")
(work / "vendor").symlink_to(Path("vendor").resolve(), target_is_directory=True)
(work / "tests").symlink_to(Path("tests").resolve(), target_is_directory=True)
lean = Path(subprocess.check_output(["mise", "which", "lean"], text=True).strip())
env = dict(os.environ, PATH=str(lean.parent) + os.pathsep + os.environ["PATH"],
           RAVEN_LEAN_OLEAN=str(work / "olean"), LEAN_PATH=str(work / "olean"))


def execute(name, cmd, expected):
    result = subprocess.run(cmd, cwd=work, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    log = work / (name + ".log")
    log.write_text(result.stdout)
    (work / (name + ".exit")).write_text(str(result.returncode) + "\n")
    if result.returncode != expected:
        raise ValueError(f"{name} exit {result.returncode}, expected {expected}, see {log}")
    return result.stdout


def cycle(file, before, after, check):
    path = work / "odin/terminal" / file
    src = path.read_text()
    if src.count(before) != 1:
        raise ValueError(f"expected unique mutation in {file}")
    check("clean", False)
    try:
        path.write_text(src.replace(before, after))
        check("mutant", True)
    finally:
        path.write_text(src)
    check("restored", False)
    if path.read_bytes() != (Path("odin/terminal") / file).read_bytes():
        raise ValueError(f"source drift in {file}")
    print(file, "clean=0 mutant=1 restored=0", flush=True)


def proof(stage, bad):
    path = "odin/terminal/parity/Parity.lean"
    out = execute("lean-" + stage, [str(Path(".raven/raven").resolve()), "lean", "prove", path],
                  1 if bad else 0)
    if bad:
        src = (work / path).read_text()
        pos = src.index("omega", src.index("theorem rebase "))
        line = src.count("\n", 0, pos) + 1
        col = pos - src.rindex("\n", 0, pos) - 1
        errors = [row for row in out.splitlines() if "error:" in row]
        if len(errors) != 1 or f"Parity.lean:{line}:{col}: error: omega could not prove" not in errors[0]:
            raise ValueError(out)
    elif f"axiom audit ok: {path} " not in out:
        raise ValueError(out)


def odin(pkg, test, reason):
    def check(stage, bad):
        name = pkg + "-" + stage
        out = execute(name, ["odin", "test", "odin/terminal/" + pkg, "-vet", "-debug", "-o:none",
                             "-define:ODIN_TEST_NAMES=" + test, "-define:ODIN_TEST_TRACK_MEMORY=true",
                             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(work / name)],
                      1 if bad else 0)
        errors = [row for row in out.splitlines() if "[ERROR]" in row]
        if bad:
            if (len(errors) != 1 or not errors[0].endswith("] " + reason)
                    or "Finished 1 test in " not in out or "The test failed." not in out or not any(
                        row.split()[:2] == ["-", test] for row in out.splitlines())):
                raise ValueError(out)
        elif errors or "The test was successful." not in out or "Finished 1 test in " not in out or "Memory tracking is enabled" not in out:
            raise ValueError(out)
    return check


cycle("parity/Parity.lean", "def runLeft (a origin : Nat) := a - origin",
      "def runLeft (a origin : Nat) := a - origin + 1", proof)
cycle("view/rowcache.odin", "return max(a, lo) - lo,", "return max(a, lo) - lo + 1,",
      odin("view", "terminal_view.parity_rebase_run", "crop [5,9) to [6,8) expected [0,2) actual [1,2)"))
cycle("app/host.odin", "\t\tfresh := host_fresh_event(h, ev)",
      "\t\tfresh := term.session_owner(s) == .Composing || host_fresh_event(h, ev)",
      odin("app", "main.parity_composition_return_redelivery_cannot_submit",
           "composingReturnTest step 4 field deliveries: expected 0 actual 1"))
