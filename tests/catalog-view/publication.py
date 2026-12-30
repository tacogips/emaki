"""Run the catalog publication cases of the shared cache boundary (test:pdf-cache).

Each selected mode compiles odin/catalog_view once and runs exactly these cases: the
pressure set of check.py plus the withdrawal, join, redraw, turn and rollback cases.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "tests" / "catalog-view"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
from check import PRESSURE_CASES  # noqa: E402

CASES = (*PRESSURE_CASES,
         "test_empty_range_withdraws_under_shared_deferral",
         "test_dormant_geometry_joins_only_current_pending_key",
         "test_quiescent_catalog_redraw_preserves_reader_age",
         "test_card_resize_preserves_peer_pending_thumbnail",
         "test_catalog_turn_withdrawal_wakes_next",
         "test_prepare_cache_publish_rollback_sweep",
         "test_publication_that_drops_a_resident_keeps_a_peer_deferral")
COUNT = 22


def main(out):
    if len(set(CASES)) != COUNT:
        raise SystemExit(f"{len(set(CASES))} catalog publication cases are named, expected {COUNT}")
    for mode in check_modes.modes():
        status, output = check_jobs.test_binary(
            "odin/catalog_view", Path(out) / f"catalog-publication-{mode}",
            ["catalog_view." + name for name in CASES],
            ["-vet", "-debug", f"-o:{mode}", "-define:ODIN_TEST_TRACK_MEMORY=true",
             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"])
        print(output, flush=True)
        if status or not re.search(rf"Finished {COUNT} tests in [^\n]*All tests were successful", output):
            raise SystemExit(f"catalog publication cases failed or incomplete in -o:{mode}")


if __name__ == "__main__":
    main(sys.argv[1])
