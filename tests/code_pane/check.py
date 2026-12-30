"""Mutation controls of the Code pane row index, wrap rule and tab display.

Usage: check.py SCRATCH_DIR. The directory is private to the run. Each control
changes one line of its own copy of the tree; the named test must then fail
after a successful build. The unchanged copy must pass the same tests first.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_jobs  # noqa: E402

WORKERS = check_jobs.workers()
ROWS = "odin/code_rows"
PANE = "odin/workspace_host"
# name, file, original, replacement, package, test
MUTATIONS = [
    ("break-at-overflow", "odin/code_rows/rows.odin",
     "at := cand if cand > start && cand <= i else i", "at := i",
     ROWS, "emaki_code_rows.breaks_by_hand"),
    ("unshifted-suffix", "odin/code_rows/index.odin",
     "copy(rows[new_end:], ix.rows[old_end:])", "copy(rows[new_end:], ix.rows[new_end:])",
     ROWS, "emaki_code_rows.index_matches_a_rebuild"),
    ("break-owner", "odin/code_rows/rows.odin",
     "if breaks[i] > at {break}", "if breaks[i] >= at {break}",
     ROWS, "emaki_code_rows.row_owner_at_a_break"),
    ("stale-text", "odin/code_rows/index.odin",
     "delete(ix.text, ix.allocator)\n\tdelete(ix.rows)\n\tix.text, ix.rows = text, rows",
     "delete(text, ix.allocator)\n\tdelete(ix.rows)\n\tix.rows = rows",
     ROWS, "emaki_code_rows.index_matches_a_rebuild"),
    ("raw-tabs", "odin/workspace_host/code_layout.odin",
     "gtext.line_init_font(&l.line, l.m.display,", "gtext.line_init_font(&l.line, l.source,",
     PANE, "emaki_workspace_host.tab_stops_agree"),
]


def run(argv):
    return check_jobs.run_limited([str(a) for a in argv], units=check_jobs.command_units(argv), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace", timeout=check_jobs.TIMEOUT)


def copy_tree(tree):
    for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
        # odin/gekko stays a link: as a copy it would be a second Gekko in the same build.
        shutil.copytree(ROOT / part, tree / part, symlinks=True, ignore=shutil.ignore_patterns(".git"))


def build(tree, package, binary):
    done = run(["odin", "build", tree / package, "-build-mode:test", f"-collection:emaki={tree / 'odin'}",
                "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"])
    if done.returncode:
        raise AssertionError(f"build of {package} failed:\n{done.stdout}")


def select(binary, tests):
    return run([binary, "-tests:" + ",".join(tests)])


def baseline(out):
    tree = out / "baseline"
    copy_tree(tree)
    for package in sorted({m[4] for m in MUTATIONS}):
        binary = out / f"clean-{Path(package).name}"
        build(tree, package, binary)
        tests = sorted({m[5] for m in MUTATIONS if m[4] == package})
        done = select(binary, tests)
        if done.returncode or f"Finished {len(tests)} test" not in done.stdout:
            raise AssertionError(f"unchanged {package} failed:\n{done.stdout}")


def mutation(out, entry):
    name, file, old, new, package, test = entry
    tree = out / name
    copy_tree(tree)
    path = tree / file
    original = path.read_text()
    if original.count(old) != 1:
        raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
    path.write_text(original.replace(old, new))
    binary = out / f"changed-{name}"
    build(tree, package, binary)
    done = select(binary, [test])
    if done.returncode == 0 or test not in done.stdout:
        raise AssertionError(f"{name}: {test} did not reject the change:\n{done.stdout}")
    return f"MUTATION_REJECTED {name} {test}"


def main():
    enabled = fault_controls.wanted("verify:code-pane", [row[:3] for row in MUTATIONS])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    if enabled:
        baseline(out)
        with ThreadPoolExecutor(WORKERS) as pool:
            for line in pool.map(lambda entry: mutation(out, entry), MUTATIONS):
                print(line)


if __name__ == "__main__":
    main()
