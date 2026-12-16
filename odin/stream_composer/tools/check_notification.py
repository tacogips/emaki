"""Verify that an observer reading the pre-commit draft breaks reset_before_notify."""
from pathlib import Path
import re
import subprocess
import tempfile

PACKAGE = Path(__file__).resolve().parents[1]
ROOT = PACKAGE.parents[1]


def run(source, log):
    result = subprocess.run(
        ["mise", "exec", "--", "lean", "-DwarningAsError=true", str(source)], cwd=ROOT,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180,
    )
    log.write_text(result.stdout)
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
    evidence = Path(tempfile.mkdtemp(prefix="observer.", dir=ROOT / ".raven"))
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


if __name__ == "__main__":
    main()
