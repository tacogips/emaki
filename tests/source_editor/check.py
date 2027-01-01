"""Compile the clean source editor once per mode and reject four isolated mutations."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

PACKAGE = Path("odin/source_editor")
PREFIX = "emaki_source_editor."
TEST_COUNT = sum(len(re.findall(r"(?m)^@\(test\)", path.read_text()))
                 for path in (ROOT / PACKAGE).glob("*_test.odin"))
CONTROLS = (
    ("no-reveal", "source.odin",
     "offset := reveal_x(x, next.text.width, next.scroll_x, MARGIN)",
     "offset := 0 * reveal_x(x, next.text.width, next.scroll_x, MARGIN)",
     "caret_past_the_edge_scrolls", "End reveals the IME rectangle"),
    ("untranslated-bounds", "geometry.odin",
     "bounds = {text.x + CARET_ROOM - offset,", "bounds = {text.x + CARET_ROOM,",
     "hit_after_sideways_scroll", "pointer selects the drawn stop at offset 137"),
    ("wide-text-clip", "source.odin",
     "clip = next.text, metrics = metrics", "clip = area, metrics = metrics",
     "gutter_pixels", "horizontal scroll preserves gutter pixels without text ink"),
    ("moving-press-owner", "geometry.odin",
     "return owner^ == .Strip", "return inside",
     "press_keeps_its_owner", "drag keeps the original press owner"),
)


def run(tree, log, args):
    with log.open("w") as output:
        try:
            result = check_jobs.run_limited(args, units=check_jobs.command_units(args), cwd=tree, stdout=output, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, timeout=check_jobs.TIMEOUT)
        except subprocess.TimeoutExpired:
            output.write(f"\nTimeout after {check_jobs.TIMEOUT}s\n")
            raise RuntimeError(f"Timed out. Complete output in {log}") from None
        output.write(f"\nExit status {result.returncode}\n")
    print(f"{log} (exit {result.returncode})", flush=True)
    return result.returncode, log.read_text(errors="replace")


def build(tree, mode, label):
    binary = tree / label
    log = tree / f"{label}-build.log"
    status, _ = run(tree, log, [
        "odin", "build", str(PACKAGE), "-build-mode:test", "-vet", f"-o:{mode}",
        "-thread-count:1", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=12345",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}",
    ])
    if status != 0:
        raise RuntimeError(f"Build failed. See {log}")
    return binary


def clean_copy(tree):
    shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)


def control(out, clean, entry):
    label, file, original, replacement, test, diagnostic = entry
    tree = out / label
    (tree / "odin").mkdir(parents=True)
    for path in (clean / "odin").iterdir():
        if path.name == PACKAGE.name:
            shutil.copytree(path, tree / PACKAGE, symlinks=True)
        else:
            (tree / "odin" / path.name).symlink_to(path, target_is_directory=path.is_dir())
    (tree / "vendor").symlink_to(clean / "vendor", target_is_directory=True)
    changed = tree / PACKAGE / file
    source = changed.read_text()
    if source.count(original) != 1:
        raise RuntimeError(f"{label} must have exactly one mutation site")
    changed.write_text(source.replace(original, replacement))
    binary = build(tree, check_modes.modes()[0], "mutant")
    log = tree / "mutant-test.log"
    status, output = run(tree, log, [str(binary), f"-tests:{PREFIX}{test}"])
    if status != 1 or "Finished 1 test in " not in output or diagnostic not in output:
        raise RuntimeError(f"Unexpected outcome for {label}. See {log}")


def main():
    enabled = fault_controls.wanted("verify:source-editor", [(name, PACKAGE / file, old) for name, file, old, *_ in CONTROLS])
    out = Path(sys.argv[1]).absolute()
    clean = out / "clean"
    clean_copy(clean)
    for mode in check_modes.modes():
        binary = build(clean, mode, f"clean-{mode}")
        log = clean / f"clean-{mode}-test.log"
        status, output = run(clean, log, [str(binary)])
        if status != 0 or f"Finished {TEST_COUNT} tests in " not in output:
            raise RuntimeError(f"Clean suite failed or did not run all tests. See {log}")
    if enabled:
        with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
            jobs = [pool.submit(control, out, clean, entry) for entry in CONTROLS]
            for job in jobs:
                job.result()


if __name__ == "__main__":
    main()
