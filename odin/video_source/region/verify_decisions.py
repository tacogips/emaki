"""Run the region decision checks independently of native video acceptance."""
from pathlib import Path
import sys

import check
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402


def verify(directory):
    directory.mkdir()
    evidence = check.evidence_directory(str(directory))
    check.decision_checks(evidence)
    refusal, = (evidence / "region-traces").glob("skipRetryTest*.itf.json")
    check.run_stage(evidence, "retirement-controls", [
        [sys.executable, "-B", "odin/video_source/region/replay/check_retirement.py",
         str(evidence / ("region-replay-" + mode)), str(refusal),
         str(evidence / ("premature-retirement-" + mode + ".itf.json"))]
        for mode in check_modes.modes()
    ])
    print("PASS region decisions, replay and premature retirement controls", evidence)


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
