"""Compare the stored replies with the replies of a persistent Odin session."""
import json
from pathlib import Path
import subprocess

import check_modes
import recorded

HERE = Path(__file__).resolve().parent


def compare(expected, actual, rows):
    expected = expected.splitlines()
    assert len(expected) == len(rows) - 1 == 211
    for n, (ref, got) in enumerate(zip(expected, actual.splitlines(), strict=True), 1):
        assert json.loads(ref) == json.loads(got), f"request {n}: {rows[n]}\nRust {ref!r}\nOdin {got!r}"


def check_commands(work, files):
    requests = files["requests.jsonl"]
    rows = requests.read_text().splitlines()
    expected = files["replies.jsonl"].read_bytes()
    for mode in check_modes.modes():
        exe = work / f"commands-{mode}"
        subprocess.run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = subprocess.check_output([exe, requests])
        compare(expected, actual, rows)
        print(f"Matched 211 command replies as JSON values (-o:{mode})")
    recorded.reject_changed_answer(lambda data: compare(data, actual, rows), expected,
                                   rb'"name":"Rectangl(e)"', "request 1:")
