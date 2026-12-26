"""The first refused cleanup must leave the import outstanding."""
import json
from pathlib import Path
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import check_jobs  # noqa: E402


def clean(exe, trace):
    p = subprocess.run([str(exe), str(trace)], capture_output=True, text=True, timeout=check_jobs.TIMEOUT)
    if p.returncode != 0 or p.stderr or p.stdout != "Replayed 1 traces (region) leaks=0 bad_frees=0\n":
        raise ValueError(f"invalid clean replay: {p!r}")


def check(exe, trace, output):
    original = trace.read_bytes()
    clean(exe, trace)
    doc = json.loads(original)
    row = doc["states"][2]
    if (row["op"] != "cancel" or row["cleanup"] is not False
            or row["s"]["a"]["phase"] != {"#bigint": "1"}
            or row["s"]["retired"] != {"#bigint": "0"}):
        raise ValueError("missing Ready cleanup refusal at step 2")
    row["s"]["retired"]["#bigint"] = "1"
    with output.open("x", encoding="utf-8") as stream:
        json.dump(doc, stream)
    p = subprocess.run([str(exe), str(output)], capture_output=True, text=True, timeout=check_jobs.TIMEOUT)
    print(p.stderr, file=sys.stderr, end="")
    source = Path(__file__).resolve().parents[1] / "region.qnt"
    expected = (
        f"{output} step 2 action cancel kind STATE_MISMATCH\n"
        f"  trace: source={source} state_index=2\n"
        '  action: Action{op = "cancel", index = 0, ok = false, encoded = false, cleanup = false}\n'
        "  detail: implementation state differs from the model\n"
        "  field retired: expected 1 actual 0\n"
        f"  replay: {exe} {output}\n"
    )
    if p.returncode != 1 or p.stdout or p.stderr != expected:
        raise ValueError(f"unexpected replay outcome: {p!r}")
    if trace.read_bytes() != original:
        raise ValueError("the original trace changed")
    clean(exe, trace)
    print("PASS clean, refused retirement mismatch at step 2, clean")


if __name__ == "__main__":
    check(*map(Path, sys.argv[1:]))
