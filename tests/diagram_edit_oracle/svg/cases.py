"""Compare complete standalone SVG bytes, including catalog defaults and labels."""
import json
import subprocess
import xml.etree.ElementTree as ET
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402


def sources(lib):
    header = dict(k="doc", v=1, id="d", title="図形", libraries=["flowchart"])
    yield [header]
    shapes = [json.loads(line) for line in lib.read_text().splitlines() if line.strip()]
    for shape in shapes:
        if shape["k"] != "shape":
            continue
        w, h = shape["defaultSize"]
        for i in range(4):
            yield [header, dict(k="el", id="box", shape=shape["id"], x=-12.5, y=23.25,
                                w=w, h=h, z="a", flipX=bool(i & 1), flipY=bool(i & 2),
                                labels={"text": "検索 & <語> 'あ'"})]
    base = dict(k="el", id="box", shape="flowchart/rect", x=1, y=2, w=100, h=40, z="a")
    for x in [2**-25, 562949953421312.25, -1125899906842624.25, 267974754781290.625]:
        yield [header, dict(base, x=x)]
    for routing in ["straight", "orthogonal", "manual"]:
        yield [header, base, dict(base, x=220, y=100, id="two", style={"fill": "#ff0000"}),
               dict(k="conn", id="c", z="a", routing=routing, label="A & <B>",
                    heads={"end": "triangle"}, waypoints=[[140, 90], [160, 22]],
                    **{"from": {"el": "box", "port": "e"}, "to": {"el": "two", "port": "w"}})]
    chain = [dict(k="style", id="s0", style={"fill": "#abcdef", "strokeWidth": 3})]
    for i in range(1, 270):
        chain.append(dict(k="style", id=f"s{i}", extends=f"s{i-1}", style={"opacity": 0.75}))
    yield [header, *chain, dict(base, **{"class": "s269"})]


def check_svg(manifest, target, src, work):
    (target / "export.rs").write_bytes((src / "export.rs").read_bytes())
    subprocess.run(["mise", "x", "rust@1.100.1", "--", "cargo", "build", "--offline",
                    "--quiet", "--manifest-path", manifest, "--example", "export"], check=True)
    rust = work / "target/debug/examples/export"
    odin = work / "odin-svg"
    subprocess.run(["odin", "build", src, "-vet", "-out:" + str(odin)], check=True)
    files = []
    for i, rows in enumerate(sources(work / "crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl")):
        p = work / f"case-{i}.jsonl"
        p.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        files.append(p)
    expected, actual = [subprocess.check_output([exe, *files]).splitlines() for exe in (rust, odin)]
    failures = []
    for p, a, b in zip(files, expected, actual, strict=True):
        ET.fromstring(b)
        if a != b:
            idx = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
            p.with_suffix(".rust.svg").write_bytes(a)
            p.with_suffix(".odin.svg").write_bytes(b)
            failures.append(f"{p.name} byte {idx}: Rust {a[idx:idx+45]!r} Odin {b[idx:idx+45]!r}")
    if failures:
        raise SystemExit(f"{len(failures)} of {len(files)} differ\n" + "\n".join(failures[:8]))
    print(f"Matched {len(files)} Rust SVG exports, including all built-in shapes and exact halfway values")

    # Verify the formatter on signed zeros, subnormals, powers of two and
    # their neighbors, and a deterministic sample of finite bit patterns.
    numbers = src / "numbers"
    native = work / "odin-numbers"
    reference = work / "rust-numbers"
    subprocess.run(["odin", "build", numbers, "-vet", "-o:" + check_modes.product(), "-out:" + str(native)], check=True)
    subprocess.run(["mise", "x", "rust@1.100.1", "--", "rustc", numbers / "reference.rs",
                    "-O", "-o", reference], check=True)
    observed = subprocess.check_output([native]).splitlines()
    if len(observed) != 68436:
        raise SystemExit(f"unexpected numeric case count {len(observed)}")
    bits = b"".join(line.split()[0] + b"\n" for line in observed)
    expected = subprocess.check_output([reference], input=bits).splitlines()
    for a, b in zip(expected, observed, strict=True):
        if a != b:
            raise SystemExit(f"SVG decimal mismatch: Rust {a!r} Odin {b!r}")
    print(f"Matched Rust Display for {len(observed)} finite binary64 values")
