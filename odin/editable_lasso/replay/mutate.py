"""Mutation and restoration controls for the editable_lasso replay.

Usage: mutate.py REPO_ROOT WORK_DIR

Each mutant is built from an isolated copy of odin/editable_lasso (the checkout
is never edited). The copy is replayed against one named directed trace and
must fail at the intended first field. The restored control is an unmutated
copy built the same way and must replay every trace green.
"""

import pathlib
import re
import shutil
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402

MUTANTS = [
    # name, old text, new text, trace, first mismatching field
    (
        "omit_revision",
        "return a.lifetime != 0 && a.published && a.inputs == now",
        "return a.lifetime != 0 && a.published",
        "edit_pending_run",
        "s.live",
    ),
    (
        "omit_lifetime",
        "if a.lifetime == 0 || req.lifetime != a.lifetime {",
        "if a.lifetime == 0 {",
        "retired_lifetime_run",
        "s.ticks",
    ),
    (
        "publication_as_tick",
        "ev, err := lasso.controller_publish(&a.controller, a.controller.token, surface(a, now))",
        "ev, err := lasso.controller_tick(&a.controller, a.controller.token, surface(a, now))",
        "notice_miss_run",
        "s.ticks",
    ),
    (
        "duplicate_delivery",
        "a.sink.deliver(a.sink.user, ev)",
        "a.sink.deliver(a.sink.user, ev)\n\t\ta.sink.deliver(a.sink.user, ev)",
        "immediate_run",
        "s.dels",
    ),
]


def build(repo: pathlib.Path, work: pathlib.Path, name: str, old: str, new: str) -> pathlib.Path:
    root = work / name
    if root.exists():
        shutil.rmtree(root)
    (root / "odin").mkdir(parents=True)
    shutil.copytree(
        repo / "odin" / "editable_lasso",
        root / "odin" / "editable_lasso",
        ignore=shutil.ignore_patterns("proofs", "*_test.odin"),
    )
    (root / "odin" / "lasso").symlink_to(repo / "odin" / "lasso")
    (root / "vendor").symlink_to(repo / "vendor")
    source = root / "odin" / "editable_lasso" / "editable_lasso.odin"
    text = source.read_text()
    if old:
        if text.count(old) != 1:
            sys.exit(f"{name}: mutation site found {text.count(old)} times")
        source.write_text(text.replace(old, new))
    binary = root / "replay"
    subprocess.run(
        ["odin", "build", str(root / "odin" / "editable_lasso" / "replay"), "-vet", "-vet-packages:main", f"-out:{binary}"],
        check=True,
    )
    return binary


def main() -> None:
    repo = pathlib.Path(sys.argv[1]).resolve()
    work = pathlib.Path(sys.argv[2]).resolve()
    traces = {p.name[: -len(".itf.json")]: p for p in work.glob("*_run.itf.json")}
    if not traces:
        sys.exit("no directed traces in " + str(work))
    for name, old, new, trace, field in MUTANTS:
        binary = build(repo, work, name, old, new)
        done = subprocess.run([str(binary), str(traces[trace])], capture_output=True, text=True)
        out = done.stdout + done.stderr
        (work / f"{name}.log").write_text(out)
        if done.returncode == 0:
            sys.exit(f"{name}: mutant was accepted on {trace}")
        first = re.search(r"field (\S+?):", out)
        if first is None or first.group(1) != field:
            sys.exit(f"{name}: first mismatch {first.group(1) if first else None}, wanted {field}\n{out}")
        print(f"{name}: rejected at {field} on {trace}")
    binary = build(repo, work, "restored", "", "")
    done = subprocess.run([str(binary), *map(str, sorted(traces.values()))], capture_output=True, text=True)
    if done.returncode != 0:
        sys.exit("restored copy failed:\n" + done.stdout + done.stderr)
    print("restored: every directed trace replays green")
    workspace_cases(repo, work)


def workspace_cases(repo: pathlib.Path, work: pathlib.Path) -> None:
    """Run the workspace attachment cases with bad memory fatal."""
    for mode in check_modes.modes():
        subprocess.run(
            ["odin", "test", "tests/editable_lasso/workspace", "-vet", "-collection:emaki=odin", f"-o:{mode}",
             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{work / ('workspace-fatal-' + mode)}"],
            cwd=repo, check=True, timeout=900, stdin=subprocess.DEVNULL,
        )


main()
