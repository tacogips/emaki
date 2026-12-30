"""Damage real recordings and the embedded SVG answers in a private copy; each must be refused."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import check
import recorded

ROOT = check.ROOT
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import fault_controls
SVG = "odin/diagram_svg"
CASES = SVG + "/testdata/recorded"
SVG_MUTATION_ANCHOR = "CASE3:<svg"
TESTS = "emaki_diagram_svg.rust_unit_test_scenes_match_rust_bytes,emaki_diagram_svg.rich_scene_matches_rust_bytes"


def damaged_records(tree):
    for directory in check.RECORDS:
        shutil.copytree(ROOT / directory, tree / directory)
    assert not check.scan_records(tree, []), "the copied recordings must pass"
    for directory in check.RECORDS:
        entry = next(iter(recorded.record(tree / directory)["files"].values()))
        path = tree / directory / entry["stored"]
        good = path.read_bytes()
        path.write_bytes(recorded.flip(good, len(good) // 2))
        errors = check.scan_records(tree, [], (directory,))
        path.unlink()
        missing = check.scan_records(tree, [], (directory,))
        path.write_bytes(good)
        for found in (errors, missing):
            assert len(found) == 1 and found[0].startswith(directory + ":"), (directory, found)
    print(f"{len(check.RECORDS)} damaged and {len(check.RECORDS)} missing recordings refused")


def planted_call(tree):
    shutil.copy(ROOT / "mise.toml", tree / "mise.toml")
    assert not check.scan_file(tree, "mise.toml")
    with (tree / "mise.toml").open("a") as out:
        out.write('\n[tasks."parity:again"]\nrun = "mise x rust@1.100.1 -- rustc main.rs"\n')
    assert len(check.scan_file(tree, "mise.toml")) == 1
    print("a planted compiler call in mise.toml refused")


def changed_svg(tree):
    result = check_jobs.run_limited(
        [sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py", SVG],
        units=max(1, check_jobs.UNITS // 2), cwd=ROOT, text=True, capture_output=True, check=True,
        timeout=check_jobs.TIMEOUT,
    )
    deps = result.stdout
    for name in sorted({p for p in deps.split() if p.startswith("odin/")} | {SVG}):
        shutil.copytree(ROOT / name, tree / name, dirs_exist_ok=True)

    def run():
        exe = tree / "svg-tests"
        check_jobs.run_limited(["odin", "build", str(tree / SVG), "-build-mode:test", "-vet", "-o:none", "-thread-count:1",
                        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{exe}"],
                       check=True, timeout=1800)
        return check_jobs.run_limited([exe, f"-tests:{TESTS}"], capture_output=True, text=True, timeout=1800)

    clean = run()
    assert clean.returncode == 0 and "Finished 2 tests" in clean.stdout + clean.stderr, clean
    path = tree / CASES / "rust_cases.txt"
    path.write_bytes(recorded.flip(path.read_bytes(), rb'^CASE3:.*?<path d="M(\d)'))
    changed = run()
    output = changed.stdout + changed.stderr
    assert changed.returncode != 0 and re.search(r"first difference at 221", output), output[-2000:]
    print("a changed byte of the embedded SVG answers refused by rich_scene_matches_rust_bytes")


if __name__ == "__main__":
    enabled = fault_controls.wanted("verify:rust-free", [
        ("changed-svg", CASES + "/rust_cases.txt", SVG_MUTATION_ANCHOR),
    ])
    with tempfile.TemporaryDirectory(prefix="rust-free-") as tmp:
        base = Path(tmp).resolve()
        def check_step(step):
            tree = base / step.__name__
            tree.mkdir()
            step(tree)

        with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
            list(pool.map(check_step, (damaged_records, planted_call, *((changed_svg,) if enabled else ()))))
