"""Compare complete standalone SVG bytes and decimal formatting."""
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET

import check_modes
import recorded

HERE = Path(__file__).resolve().parent


def compare_svg(expected, actual, documents):
    failures = []
    for p, want, got in zip(documents, expected.splitlines(), actual.splitlines(), strict=True):
        ET.fromstring(got)
        if want != got:
            i = next((i for i, (a, b) in enumerate(zip(want, got)) if a != b), min(len(want), len(got)))
            failures.append(f"{p.name} byte {i}: Rust {want[i:i+45]!r} Odin {got[i:i+45]!r}")
    assert not failures, f"{len(failures)} of {len(documents)} differ\n" + "\n".join(failures[:8])


def compare_numbers(expected, actual):
    expected, actual = expected.splitlines(), actual.splitlines()
    assert len(expected) == len(actual) == 68436
    for want, got in zip(expected, actual):
        assert want == got, f"SVG decimal mismatch: Rust {want!r} Odin {got!r}"


def check_svg(work, files):
    names = recorded.bundle(HERE.parent / "recorded", "svg-documents.json")
    documents = [files[name] for name in names]
    assert len(documents) == 53
    expected = files["svg.txt"].read_bytes()
    for mode in check_modes.modes():
        exe = work / f"svg-{mode}"
        subprocess.run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = subprocess.check_output([exe, *documents])
        compare_svg(expected, actual, documents)
        print(f"Matched {len(documents)} SVG exports (-o:{mode})")
    recorded.reject_changed_answer(lambda data: compare_svg(data, actual, documents), expected,
                                   rb"\A<sv(g)", "case-0.jsonl byte 3")

    # Signed zeros, subnormals, powers of two, neighbors and fixed random bit patterns.
    exe = work / "numbers"
    subprocess.run(["odin", "build", HERE / "numbers", "-vet", f"-o:{check_modes.product()}", f"-out:{exe}"],
                   check=True)
    numbers = files["numbers.txt"].read_bytes()
    observed = subprocess.check_output([exe])
    compare_numbers(numbers, observed)
    recorded.reject_changed_answer(lambda data: compare_numbers(data, observed), numbers,
                                   rb"\A0x0+ (0)$", "SVG decimal mismatch")
    print("Matched 68436 finite binary64 values")
