"""Run identical JSON requests through persistent Rust and Odin sessions."""
import json
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402


def requests():
    yield dict(k="shape", v=1, id="rect", name="Rectangle", category="basic",
               defaultSize=[100, 100], ports=[dict(id="p", x=10, y=20)],
               pathLst=[dict(cmds=[dict(op="moveTo", x=0, y=0)])])
    yield dict(cmd="list_shapes")
    yield dict(cmd="undo")
    yield dict(cmd="apply_ops", ops=[
        dict(op="add_element", id="abcdef-one", shape="rect", x=10, y=20),
        dict(op="add_element", id="abcdef-two", shape="rect", x=80, y=90),
        dict(op="set_scene_meta", scene="main", name="図形"),
    ])
    for i in range(16):
        move = dict(op="move_elements", ids=["abcdef-one"], dx=i-8, dy=2)
        yield dict(cmd="apply_ops", ops=[move])
        yield dict(cmd="undo")
        yield dict(cmd="apply_ops", ops=[move, dict(move, ids=["missing"])])
        yield dict(cmd="redo")
        yield dict(cmd="set_camera", panX=i, panY=-i, zoom=2)
        yield dict(cmd="zoom_at", screenX=i, screenY=100, zoom=1.5)
        yield dict(cmd="fit_to_content", viewportW=800, viewportH=600)
        yield dict(cmd="scene_outline")
        for key in ["abcdef-one", "abcdef", "missing"]:
            yield dict(cmd="get_element", id=key)
        yield dict(cmd="export_jsonl")
        yield dict(cmd="export_svg")


def check_commands(manifest, target, root, work):
    rows = [json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in requests()]
    data = work / "requests.jsonl"
    data.write_text("\n".join(rows))
    (target / "commands.rs").write_bytes((root / "reference.rs").read_bytes())
    expected = subprocess.check_output([
        "mise", "x", "rust@1.100.1", "--", "cargo", "run", "--offline",
        "--quiet", "--manifest-path", manifest, "--example", "commands", "--", data
    ]).splitlines()
    if len(expected) != len(rows)-1:
        raise SystemExit("Rust reply count mismatch")
    for mode in check_modes.modes():
        exe = work / "commands"
        subprocess.run(["odin", "build", root, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = subprocess.check_output([exe, data]).splitlines()
        for n, (ref, got) in enumerate(zip(expected, actual, strict=True), 1):
            if json.loads(ref) != json.loads(got):
                raise SystemExit(f"request {n}: {rows[n]}\nRust {ref!r}\nOdin {got!r}")
        print(f"Matched {len(expected)} Rust command replies as JSON values (-o:{mode})")
