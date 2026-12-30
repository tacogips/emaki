"""Run single-decision controls on isolated copies, accepting only exact differences."""
import difflib
from pathlib import Path
import shutil
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_jobs  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CASES = {
    "surface": ("media_playback/avfoundation/route.odin",
                "case !i.surface: plan.reason = .Missing_Surface",
                "case false: plan.reason = .Missing_Surface",
                "missing-surface 1 route", "Software", "Native"),
    "seek": ("media_playback/session.odin",
             "dropped := retire_locked(impl)\n\tinvalidate_display_locked(impl)\n\timpl.request_gen += 1",
             "dropped := retire_locked(impl)\n\timpl.request_gen += 1",
             "same-slot 2 acquire", "Empty", "OK"),
    "pending": ("video_source/decisions/decisions.odin",
                "case .GPU_Error:\n\t\treturn {phase = .Vacant, retired = true}\n\tcase .Pending, .Other_Error:",
                "case .GPU_Error, .Pending:\n\t\treturn {phase = .Vacant, retired = true}\n\tcase .Other_Error:",
                "bound-pending 1 outstanding", "1", "0"),
    "refs": ("media_playback/avfoundation/provider.odin",
             "intrinsics.atomic_add(refs, 1)", "intrinsics.atomic_add(refs, 0)",
             "emit 1 refs", "2", "1"),
}


def observe(work, key, stage):
    binary = work / stage
    commands = [
        ["odin", "build", "odin/video_source/mutations", "-vet", "-warnings-as-errors",
         "-strict-style", "-out:" + str(binary)],
        [binary, key],
    ]
    for step, cmd in zip(["build", "observe"], commands):
        try:
            result = subprocess.run(cmd, cwd=work, capture_output=True, timeout=check_jobs.TIMEOUT)
        except subprocess.TimeoutExpired as exc:
            (work / f"{stage}-{step}.out").write_bytes(exc.stdout or b"")
            (work / f"{stage}-{step}.err").write_bytes(exc.stderr or b"")
            (work / f"{stage}-{step}.status").write_text(f"timeout after {check_jobs.TIMEOUT} seconds\n")
            raise
        except OSError as exc:
            (work / f"{stage}-{step}.out").write_bytes(b"")
            (work / f"{stage}-{step}.err").write_text(f"launch failed: {exc}\n")
            (work / f"{stage}-{step}.status").write_text("launch failed\n")
            raise
        (work / f"{stage}-{step}.status").write_text(f"exit {result.returncode}\n")
        for ext, data in (("out", result.stdout), ("err", result.stderr)):
            (work / f"{stage}-{step}.{ext}").write_bytes(data)
        result.check_returncode()
        if result.stderr:
            raise ValueError(f"unexpected {stage} {step} stderr in {work}")
    return result.stdout.decode()


def verify(path):
    for key, (source, old, new, label, expected, changed) in CASES.items():
        work = path / key
        work.mkdir()
        shutil.copytree(ROOT/"odin", work/"odin", symlinks=True, ignore=shutil.ignore_patterns(".git"))
        target = work / "odin" / source
        pristine = target.read_text()
        if pristine.count(old) != 1:
            raise ValueError(f"expected one mutation site in {target}")
        clean = observe(work, key, "baseline")
        if clean != f"{label} {expected}\n":
            raise ValueError(f"{key} invalid baseline {clean!r}")
        altered = pristine.replace(old, new)
        diff = difflib.unified_diff(pristine.splitlines(True), altered.splitlines(True), source, source)
        (work/"control.diff").write_text("".join(diff))
        try:
            target.write_text(altered)
            observed = observe(work, key, "changed")
        finally:
            target.write_text(pristine)
        restored = observe(work, key, "restored")
        if restored != clean or observed != f"{label} {changed}\n" or observed == clean:
            raise ValueError(f"{key} unexpected result {observed!r} or restoration {restored!r}")
        message = f"{label} expected={expected} actual={changed} restored={expected}"
        (work/"comparison.log").write_text(message+"\n")
        print(message, flush=True)


if __name__ == "__main__":
    if not fault_controls.wanted("verify:video-source", [
        (name, Path("odin") / src, old) for name, (src, old, *_) in CASES.items()
    ]):
        sys.exit(0)
    work = Path(tempfile.mkdtemp(prefix="video-controls.", dir=raven_home.output_dir()))
    print(work, flush=True)
    verify(work)
