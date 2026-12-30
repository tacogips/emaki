"""The mutation driver with every process stubbed: nothing is compiled or run.

Each control applies to exactly one place of the real sources, the unchanged
tree runs first, a control that the test accepts fails the driver, and every
process has the shared deadline.
"""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("code_pane_check", ROOT / "tests/code_pane/check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)
import check_modes


def drive(scratch, accept=None, enabled=True):
    """Runs the driver. accept names a control whose changed test passes."""
    calls = []

    def copy_tree(tree):
        for file in {m[1] for m in check.MUTATIONS}:
            path = tree / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text((ROOT / file).read_text())

    def run(argv, **options):
        argv = [str(a) for a in argv]
        calls.append((argv, options.get("timeout")))
        if argv[0] == "odin":
            return subprocess.CompletedProcess(argv, 0, "", None)
        tests = argv[1].removeprefix("-tests:").split(",")
        label = Path(argv[0]).name
        failed = label.startswith("changed-") and label != f"changed-{accept}"
        out = f"Finished {len(tests)} tests\n" + "".join(f" - {t}\n" for t in tests if failed)
        return subprocess.CompletedProcess(argv, int(failed), out, None)

    check.copy_tree, subprocess.run = copy_tree, run
    check.sys.argv = ["check.py", str(scratch)]
    mode = "1" if enabled else ""
    with patch.dict(os.environ, {check_modes.CONTROLS_ENV: mode, check_modes.ENV: ""}), \
            contextlib.redirect_stdout(io.StringIO()) as text:
        check.main()
    return calls, text.getvalue()


def main():
    real = subprocess.run, check.copy_tree, list(sys.argv)
    try:
        with tempfile.TemporaryDirectory() as directory:
            calls, output = drive(Path(directory) / "off", enabled=False)
            assert calls == [] and "fault controls left out" in output, (calls, output)
            calls, output = drive(Path(directory) / "clean")
            assert check.WORKERS <= 3
            assert all(limit is not None and limit >= 1800 for _, limit in calls), calls
            assert output.count("MUTATION_REJECTED") == len(check.MUTATIONS), output
            first_changed = next(i for i, (argv, _) in enumerate(calls) if "changed-" in argv[0])
            clean = [argv for argv, _ in calls[:first_changed] if "clean-" in argv[0]]
            assert len(clean) == 2, "the unchanged packages ran first"
            for name, *_ in check.MUTATIONS:
                try:
                    drive(Path(directory) / name, accept=name)
                except AssertionError as err:
                    assert name in str(err), err
                else:
                    raise AssertionError(f"{name} passed although its test accepted the change")
    finally:
        subprocess.run, check.copy_tree, sys.argv = real
    print("CODE_PANE_DRIVER_OK")


if __name__ == "__main__":
    main()
