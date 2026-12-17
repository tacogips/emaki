"""Verify that an observer reading the pre-commit draft breaks reset_before_notify."""
from pathlib import Path
import re
import subprocess
import tempfile
import sys

PACKAGE = Path(__file__).resolve().parents[1]
ROOT = PACKAGE.parents[1]


def run(source, log):
    result = subprocess.run(
        ["mise", "exec", "--", "lean", "-DwarningAsError=true", str(source)], cwd=ROOT,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
    )
    log.write_text(result.stdout + "\nexit " + str(result.returncode) + "\n")
    return result


def main():
    source = PACKAGE / "proofs/Verified.lean"
    original = source.read_text()
    before = "(committed, observe committed)"
    if original.count(before) != 1:
        raise SystemExit("expected a unique observer publication")
    start = original.index("theorem reset_before_notify ")
    end = original.index("theorem submission_fresh_id ", start)
    first = original.count("\n", 0, start) + 1
    last = original.count("\n", 0, end) + 1
    evidence = Path(sys.argv[1]) if len(sys.argv) == 2 else Path(tempfile.mkdtemp(prefix="observer.", dir=ROOT / ".raven"))
    if not evidence.is_dir() or any(evidence.iterdir()):
        raise SystemExit("observer evidence directory must be empty")
    print(evidence)
    for label in ("baseline", "stale", "restored"):
        if source.read_text() != original:
            raise SystemExit("proof changed during check")
        path = source
        if label == "stale":
            path = evidence / "Stale.lean"
            path.write_text(original.replace(before, "(committed, observe s)"))
        result = run(path, evidence / (label + ".log"))
        if source.read_text() != original:
            raise SystemExit("proof changed during check")
        if label != "stale":
            if result.returncode or result.stdout.strip():
                raise SystemExit(f"{label} did not pass cleanly")
            continue
        diagnostic = re.fullmatch(
            re.escape(str(path)) + r":(\d+):\d+: error: unsolved goals\s+s : SubmissionState\s+⊢ False\s*",
            result.stdout,
        )
        if result.returncode != 1 or not diagnostic or not first <= int(diagnostic[1]) < last:
            raise SystemExit("expected exactly the stale observer failure in reset_before_notify")
    print("reset_before_notify accepted the original and rejected the stale observer")

    # The reviewed geometry contract requires every pixel to belong to one
    # pane. Flooring both halves loses one pixel for odd heights.
    split = "(height / 2, height - height / 2)"
    if original.count(split) != 1:
        raise SystemExit("expected a unique pane split")
    start = original.index("theorem split_partition ")
    end = original.index("def clampTop ", start)
    first = original.count("\n", 0, start) + 1
    last = original.count("\n", 0, end) + 1
    for label in ("split-baseline", "split-mutant", "split-restored"):
        if source.read_text() != original:
            raise SystemExit("proof changed during check")
        path = source
        if label == "split-mutant":
            path = evidence / "Split.lean"
            path.write_text(original.replace(split, "(height / 2, height / 2)"))
        result = run(path, evidence / (label + ".log"))
        if source.read_text() != original:
            raise SystemExit("proof changed during check")
        if label != "split-mutant":
            if result.returncode or result.stdout.strip():
                raise SystemExit(f"{label} did not pass cleanly")
            continue
        diagnostic = re.fullmatch(
            re.escape(str(path)) + r":(\d+):\d+: error: omega could not prove the goal:\s+"
            r"a possible counterexample may satisfy the constraints\s+"
            r"a ≥ 0\s+where\s+a := ↑height / 2\s*", result.stdout,
        )
        if result.returncode != 1 or not diagnostic or not first <= int(diagnostic[1]) < last:
            raise SystemExit("expected exactly the odd-height failure in split_partition")
    print("split_partition accepted the original and rejected the odd-height mutant")


if __name__ == "__main__":
    main()
