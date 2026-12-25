"""Run the region regressions that need no benchmark.

This entry publishes no suite manifest and is not release verification.
"""
import os
from pathlib import Path
import sys

import check
from tests import run as protocol
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402


def verify(directory):
    directory.mkdir()
    evidence = check.evidence_directory(str(directory))
    check.require_region_tests()
    check.run_stage(evidence, "controls", [
        [sys.executable, "-B", "odin/video_source/region/closures_test.py"],
        [sys.executable, "-B", "odin/video_source/region/tests/run_test.py"],
    ])
    check.run_stage(evidence, "closures", [
        [sys.executable, "-B", "odin/video_source/region/closures.py",
         str(evidence / "region-closures")],
    ])
    validation = dict(os.environ, MTL_DEBUG_LAYER="1")
    decisions = check.ROOT / "odin/video_source/decisions"
    names = protocol.expected_names(decisions)
    for stage, mode in check_modes.select(("debug", "none"), ("speed", "speed")):
        results = []
        check.run_stage(evidence, stage, [
            protocol.test_command(decisions, evidence / ("decisions-" + stage), mode),
        ], env=validation, results=results)
        if len(results) != 1:
            raise ValueError(f"incomplete decision checks for {stage}")
        protocol.audit_protocol(*results[0], names)
    # The runner stages its own copy and audits the private bridge in every selected mode.
    check.run_stage(evidence, "private-bridge", [
        [sys.executable, "-B", "odin/video_source/region/tests/run.py",
         str(evidence / "private-bridge-tree")],
    ], env=validation)
    check.consumer_control(evidence)
    print("PASS region regressions without benchmark", evidence)


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
