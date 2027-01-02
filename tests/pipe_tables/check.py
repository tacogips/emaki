"""Run selected pipe table tests and reject isolated source mutations."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls

SUITES = {
    "tests/pipe_tables": ("reader_test.odin", "columns_test.odin"),
    "odin/rich_layout": ("columns_test.odin",),
    "odin/document_host": ("cells_test.odin",),
    "odin/document_host/native": ("grid_test.odin", "djot_test.odin"),
    "odin/rich_editor": ("source_resize_test.odin",),
    "odin/rich_paint": ("caret_room_test.odin",),
    "odin/source_editor": ("geometry_test.odin", "caret_room_test.odin"),
    "odin/text_cache": ("cache_test.odin",),
    "odin/diagram_view": ("label_gap_test.odin",),
}

# Each control edits exactly one statement in a private tree.
CONTROLS = (
    ("escape-ignored", "odin/markup/pipe_table.odin", "c == '|' && !odd", "c == '|'",
     "tests/pipe_tables", "escaped_pipes"),
    ("uneven-header", "odin/markup/pipe_table.odin", "if have_header != have_delimiter {return 0}",
     "if have_header != have_delimiter {return count}", "tests/pipe_tables", "not_a_table"),
    ("columns-grow", "odin/markup_view/columns.odin", "out[i] = max(from, min(to, lo))", "out[i] = max(from, min(to, lo + 1))",
     "tests/pipe_tables", "columns_share_the_pane"),
    ("cells-stack", "odin/rich_layout/columns.odin", "layout_text(b, box.bytes, {})",
     "layout_text(b, box.bytes, stack)", "odin/rich_layout", "cells_wrap_inside_their_box"),
    ("first-line-only", "odin/document_host/cells.odin", "cell_distance(y, cell.y, cell.y + cell.h)",
     "cell_distance(0*y, cell.y, cell.y + cell.h)", "odin/document_host", "a_tall_row_takes_clicks_in_its_cells"),
    ("fixed-budget", "odin/rich_layout/source_budget.odin",
     "return u64(max(SOURCE_CACHE_MIN, max(bytes, 0) * SOURCE_CACHE_PER_BYTE))",
     "return SOURCE_CACHE_MIN", "odin/rich_editor", "budget_follows_the_text"),
    ("stale-width", "odin/rich_layout/refresh.odin", "box.w = sat_i32(f32(max(inputs.viewport.w, 0)))",
     "box.w = row.visual.box.w", "odin/rich_layout", "width_change_equals_a_cold_build"),
    ("caret-on-letter", "odin/rich_paint/plan.odin", "rect.x -= rect.width", "rect.x += 0",
     "odin/rich_paint", "caret_leaves_the_first_letter"),
    ("label-on-line", "odin/diagram_view/frame.odin", "stroke_connector(b, pts, gap, stl, color)",
     "stroke_connector(b, pts, {}, stl, color)", "odin/diagram_view", "edge_label_has_a_gap"),
    ("victim-order", "odin/text_cache/cache.odin", "[2]bool{false, true}",
     "[2]bool{true, false}", "odin/text_cache", "victims_follow_the_scan_order"),
)


def test_names(package, files):
    names = []
    for file in files:
        text = (ROOT / package / file).read_text()
        prefix = re.search(r"(?m)^package (\w+)", text)[1]
        found = re.findall(r"(?m)^@\(test\)\s+(\w+)\s*::", text)
        if not found:
            raise RuntimeError(f"{package}/{file} has no tests")
        names.extend(f"{prefix}.{name}" for name in found)
    return names


def run(tree, log, args):
    with log.open("w") as output:
        output.write(f"$ {args!r}\n")
        output.flush()
        try:
            p = check_jobs.run_limited(args, cwd=tree, stdin=subprocess.DEVNULL, stdout=output,
                                       stderr=subprocess.STDOUT, timeout=1800)
        except subprocess.TimeoutExpired:
            output.write("\nTimed out after 1800 seconds\n")
            raise RuntimeError(f"Timed out. Complete log: {log}") from None
        output.write(f"\nExit status {p.returncode}\n")
    print(f"{log} (exit {p.returncode})", flush=True)
    return p.returncode, log.read_text(errors="replace")


def build(tree, out, package, mode):
    binary = out / "test"
    status, _ = run(tree, out / "build.log", [
        "odin", "build", package, "-build-mode:test", "-thread-count:1", "-vet", f"-o:{mode}",
        "-collection:emaki=odin", "-define:ODIN_TEST_INLINE=true",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}",
    ])
    if status != 0:
        raise RuntimeError(f"{package} failed to build. Complete log: {out / 'build.log'}")
    return binary


def test(tree, out, binary, names, expected):
    log = out / "test.log"
    status, text = run(tree, log, [str(binary), "-tests:" + ",".join(names)])
    if status != expected or not re.search(rf"Finished {len(names)} tests? in", text):
        raise RuntimeError(f"Unexpected test result. Complete log: {log}")
    if expected == 1 and not re.search(r"(?m)^ - " + re.escape(names[0]) + r"\b", text):
        raise RuntimeError(f"The intended test did not reject the control. Complete log: {log}")


def baseline(out, package, mode, names):
    job = out / (package.replace("/", "-") + "-" + mode)
    job.mkdir()
    test(ROOT, job, build(ROOT, job, package, mode), names, 0)


def control(out, row, names):
    name, path, old, new, package, case = row
    job = out / name
    tree = job / "tree"
    tree.mkdir(parents=True)
    shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
    shutil.copytree(ROOT / "tests/pipe_tables", tree / "tests/pipe_tables", symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    changed = tree / path
    original = changed.read_text()
    if original.count(old) != 1:
        raise RuntimeError(f"{name} does not have exactly one mutation site")
    changed.write_text(original.replace(old, new))
    selected = [test for test in names[package] if test.rsplit(".", 1)[-1] == case]
    if len(selected) != 1:
        raise RuntimeError(f"{name} does not select exactly one test")
    test(tree, job, build(tree, job, package, check_modes.modes()[0]), selected, 1)


def main():
    enabled = fault_controls.wanted("verify:pipe-tables", [row[:3] for row in CONTROLS])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    names = {p: test_names(p, files) for p, files in SUITES.items()}
    with ThreadPoolExecutor(max_workers=min(3, check_jobs.workers())) as pool:
        jobs = [pool.submit(baseline, out, p, mode, tests)
                for mode in check_modes.modes() for p, tests in names.items()]
        for job in jobs:
            job.result()
        if enabled:
            for job in [pool.submit(control, out, row, names) for row in CONTROLS]:
                job.result()
    print("PIPE_TABLES_OK", flush=True)


if __name__ == "__main__":
    main()
