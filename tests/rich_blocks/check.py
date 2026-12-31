"""The never-shown Rich pane fixture, then the mutation controls.

Usage: check.py RUN_DIR SUITE_DIR. RUN_DIR is private to the run. SUITE_DIR holds the
unmutated test binaries SUITE-MODE that verify:rich-blocks built; each clean baseline
selects its one test from them, so only the mutants are compiled here.
"""
from pathlib import Path
import sys

sys.path.insert(0, "tests")
import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
sys.path.append(str(Path(__file__).resolve().parent))
import controls  # noqa: E402

PHASES = ("Init", "Service", "Draw", "Close")
SCENARIOS = [
    "compose", "chord_and_return", "chooser_key", "blur_unbinds",
    "toolbar_elements", "toolbar_press", "toolbar_marked_text", "toolbar_quiet",
    "toolbar_hidden", "toolbar_resized", "close_while_composing",
]


def run_fixtures(out):
    for mode in check_modes.modes():
        binary = out / f"rich-blocks-{mode}"
        silent.build(["odin", "build", "tests/rich_blocks", "-vet", "-collection:emaki=odin",
                      "-define:WORKSPACE_QUERY_FIXTURE=true", f"-o:{mode}", f"-out:{binary}"],
                     check_jobs.TIMEOUT)
        label = f"rich-blocks {mode}"
        result = silent.run_direct([binary], check_jobs.TIMEOUT)
        sys.stdout.write(result.stdout.decode(errors="replace"))
        sys.stderr.write(result.stderr.decode(errors="replace"))
        silent.require_inert(result, PHASES, label)
        result.check_returncode()
        lines = result.stdout.decode().splitlines()
        seen = [line.removeprefix("SCENARIO ") for line in lines if line.startswith("SCENARIO ")]
        if seen != SCENARIOS or "RICH_BLOCKS_OK" not in lines:
            raise AssertionError(f"{label}: scenarios {seen}")


def main(argv):
    if len(argv) != 3:
        raise SystemExit(__doc__)
    out, suites = Path(argv[1]).resolve(), Path(argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    run_fixtures(out)
    controls.run(out / "controls", suites)


if __name__ == "__main__":
    main(sys.argv)
