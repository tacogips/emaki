"""Compare typed editor observations with the original Rust command implementation."""
from pathlib import Path
import subprocess
import tarfile
import io
import json
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parent
BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"
MODE = sys.argv[1] if len(sys.argv) == 2 else "edit"
if MODE not in ("jsonl", "svg", "edit", "command"):
    raise SystemExit("expected edit, jsonl, svg or command")
WORK = Path(".raven") / (MODE + "-oracle-" + BASE[:12])


def output(*cmd):
    return subprocess.check_output(cmd)


def prepare():
    WORK.mkdir(parents=True, exist_ok=True)
    crate = "crates/emaki-diagram-core"
    source = output("git", "archive", BASE, "Cargo.toml", "Cargo.lock", crate,
                    "crates/emaki-gpui/assets/shapes")
    with tarfile.open(fileobj=io.BytesIO(source)) as archive:
        archive.extractall(WORK, filter="data")
    manifest = WORK / "Cargo.toml"
    cargo = manifest.read_text()
    deps = [line for line in cargo.splitlines() if line.startswith(("serde =", "serde_json ="))]
    manifest.write_text(cargo[:cargo.index("members =")] + f'members = ["{crate}"]\n'
                        + cargo[cargo.index("[workspace.package]"):cargo.index("[workspace.dependencies]")]
                        + "[workspace.dependencies]\n" + "\n".join(deps) + "\n")
    target = WORK / crate / "examples"
    target.mkdir(exist_ok=True)
    return manifest, target


def check_editor(manifest, target):
    (target / "observe.rs").write_bytes((ROOT / "reference.rs").read_bytes())
    expected = output("mise", "x", "rust@1.100.1", "--", "cargo", "run", "--offline",
                      "--quiet", "--manifest-path", manifest, "--example", "observe").splitlines()
    if len(expected) != 64 * 48:
        raise SystemExit(f"unexpected reference length {len(expected)}")
    for mode in check_modes.modes():
        exe = WORK / ("observe-" + mode)
        subprocess.run(["odin", "build", ROOT, "-vet", "-o:" + mode, "-out:" + str(exe)], check=True)
        actual = output(exe).splitlines()
        for i, (a, b) in enumerate(zip(expected, actual, strict=True)):
            if a != b:
                raise SystemExit(f"seed {i//48} step {i%48}: Rust {a!r} Odin {b!r}")
        print(f"{len(actual)} Rust editor transitions matched (-o:{mode})")


def check_jsonl(manifest, target):
    src = ROOT / "jsonl"
    (target / "roundtrip.rs").write_bytes((src / "roundtrip.rs").read_bytes())
    subprocess.run(["mise", "x", "rust@1.100.1", "--", "cargo", "build", "--offline",
                    "--quiet", "--manifest-path", manifest, "--example", "roundtrip"], check=True)
    rust = WORK / "target/debug/examples/roundtrip"
    odin = WORK / "odin-jsonl"
    subprocess.run(["odin", "build", src, "-vet", "-out:" + str(odin)], check=True)
    data = WORK / "fixture.jsonl"
    rows = [dict(k="doc", v=1, id="d", title="図形と検索", libraries=[], future={"a": 1})]
    for i in range(256):
        rows.append(dict(k="el", id=f"要素{i}", shape="rect", x=-0.0 if not i else i / 7,
                         y=12.50, w=10, h=20, z=str(255-i),
                         future={"nested": [1, 2, "行\n\t", None, True], "値": 10.0 ** (i % 40 - 20)}))
    rows.append(dict(k="future", data={"x": 1, "text": "🦎", "max": 2**64 - 1}))
    data.write_bytes("".join(json.dumps(r, ensure_ascii=False) + "\r\n" for r in rows).encode())
    for n in range(2):
        expected, actual = output(rust, data), output(odin, data)
        if expected != actual:
            (WORK / "rust.jsonl").write_bytes(expected)
            (WORK / "odin.jsonl").write_bytes(actual)
            i = next((i for i,(a,b) in enumerate(zip(expected, actual)) if a != b), min(len(expected), len(actual)))
            raise SystemExit(f"pass {n+1} byte {i}: Rust {expected[i:i+80]!r} Odin {actual[i:i+80]!r}")
        if n == 1 and data.read_bytes() != actual:
            raise SystemExit("serialization is not stable")
        data.write_bytes(actual)
    print(f"Matched Rust JSONL twice, {len(rows)} input records, {len(actual)} output bytes")


if __name__ == "__main__":
    manifest, target = prepare()
    if MODE == "svg":
        from svg.cases import check_svg
        check_svg(manifest, target, ROOT / "svg", WORK)
    elif MODE == "command":
        from command.cases import check_commands
        check_commands(manifest, target, ROOT / "command", WORK)
    elif MODE == "jsonl":
        check_jsonl(manifest, target)
    else:
        check_editor(manifest, target)
