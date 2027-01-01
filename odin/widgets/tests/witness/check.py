"""Check the exact, first observable difference from each isolated mutation."""
from hashlib import sha256
import json
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "scripts"))
import fault_controls

ROOT = Path.cwd()
CASES = {
    "edge": (3, "ui.add_target(&d.window, b.id, b.rect, .Ordinary, true, {})",
             "ui.add_target(&d.window, b.id, b.rect, .Overlay, true, {})"),
    "staleRelease": (4, "pick.kind == .Target && pick.id == arm && found",
                     "(true || (pick.kind == .Target && pick.id == arm)) && found"),
}


def run(*args):
    print(ROOT, shlex.join(map(str, args)), flush=True)
    r = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       timeout=180)
    print(r.stdout, "exit", r.returncode, flush=True)
    r.check_returncode()
    return r.stdout


def check(key, step, old, new, evidence):
    work = Path(tempfile.mkdtemp(dir=evidence, prefix="mut."))
    src = work / "odin/widgets"
    shutil.copytree(ROOT / "odin/widgets", src, symlinks=True)
    if any(p.is_symlink() for p in src.rglob("*")):
        raise ValueError("unexpected symlink in widgets")
    for path in ("odin/controls", "odin/gekko", "odin/decor", "odin/document", "vendor/raven"):
        target = work / path
        target.parent.mkdir(exist_ok=True)
        target.symlink_to((ROOT / path).resolve(strict=True), target_is_directory=True)
    state = src / "state.odin"
    original = state.read_bytes()
    digest = sha256(original).digest()
    if original.count(old.encode()) != 1:
        raise ValueError(f"{key} mutation anchor changed")

    def compare(mode):
        binary, deps = work / mode, work / (mode + ".json")
        run("odin", "build", src / "tests/witness", "-vet", f"-collection:emaki={work}/odin",
            f"-out:{binary}", "-export-dependencies:json", f"-export-dependencies-file:{deps}")
        files = {Path(f).resolve() for f in json.loads(deps.read_text())["source_files"]}
        if state.resolve() not in files or any(f.is_relative_to(ROOT / "odin/widgets") for f in files):
            raise ValueError("build did not isolate the production source")
        lines = run(binary, key).splitlines()
        expected = [f"{key} {i} match" for i in range(step + 1)]
        if mode == "mutated":
            expected[-1] = f"{key} {step} mismatch"
        if lines != expected:
            raise ValueError(f"{mode}: expected {expected}, got {lines}")

    compare("clean")
    try:
        state.write_bytes(original.replace(old.encode(), new.encode()))
        compare("mutated")
    finally:
        state.write_bytes(original)
    if sha256(state.read_bytes()).digest() != digest:
        raise ValueError("restoration failed")
    compare("restored")


if __name__ == "__main__":
    if not fault_controls.wanted("verify:widgets", [
        (name, "odin/widgets/state.odin", case[1]) for name, case in CASES.items()
    ], ROOT):
        sys.exit(0)
    for name, case in CASES.items():
        check(name, *case, Path(sys.argv[1]))
    print("verified edge and staleRelease deltas")
