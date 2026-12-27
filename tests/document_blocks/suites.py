"""The test suites of verify:document-blocks.

Usage: suites.py WORK

Each suite is built and run once per mode of scripts/check_modes.py, then the three release
paths run with the thread sanitizer. Suites are independent and run side by side.
DOCUMENT_BLOCKS_VECTORS names the Lean vectors for the path cases.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

INLINE = "-define:ODIN_TEST_INLINE=true"
# name: package directory, test package, extra flags, tests
SUITES = {
    "players": ("odin/document_blocks/players", "document_blocks_players", [],
                ["eviction_order", "sticky_while_visible", "shut_is_final", "drained_only_from_draining"]),
    "access": ("odin/media_access", "media_access", [], ["vectors", "walk", "no_roots"]),
    "owner": ("odin/document_blocks", "document_blocks", [],
              ["image_pixels", "image_fallback_text", "video_plays_and_stops", "video_failure_reason",
               "video_refused_path", "third_video_waits", "canvas_document", "canvas_missing_is_empty",
               "custom_results", "nothing_blanks", "allocation_failures", "release_orders", "attach_without_draw"]),
    "viewer": ("tests/document_blocks", "document_blocks_tests", [INLINE],
               ["viewer_shows_blocks", "viewer_replaces_canvases", "commit_then_refuse",
                "viewer_closes_while_decoding"]),
}
# suite name: package directory, test package, extra flags, tests
THREAD = {
    "owner": ("odin/document_blocks", "document_blocks", [], ["release_orders"]),
    "viewer": ("tests/document_blocks", "document_blocks_tests", [INLINE], ["viewer_closes_while_decoding"]),
    "editor": ("odin/editor_video", "editor_video", [INLINE], ["poster_release_orders"]),
}


def jobs():
    for mode in check_modes.modes():
        for name, suite in SUITES.items():
            yield f"{name}-{mode}", suite, ["-o:" + mode]
    for name, suite in THREAD.items():
        yield f"{name}-thread", suite, ["-debug", "-o:none", "-sanitize:thread"]


def run(work, job):
    """Returns the failure message of one suite, or an empty string."""
    name, (directory, package, extra, tests), mode = job
    flags = [*mode, "-vet", "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", *extra]
    code, output = check_jobs.test_binary(directory, work / name, [f"{package}.{t}" for t in tests], flags)
    log = work / (name + ".log")
    log.write_text(output)
    plural = "" if len(tests) == 1 else "s"
    if code or f"Finished {len(tests)} test{plural} in" not in output or "ThreadSanitizer" in output:
        return f"{name} failed (exit {code}), see {log}\n{output[-6000:]}"
    print(f"SUITE_OK {name} {len(tests)}", flush=True)
    return ""


def main(argv):
    if len(argv) != 1:
        print("usage: suites.py WORK", file=sys.stderr)
        return 2
    work = Path(argv[0]).resolve()
    with ThreadPoolExecutor(check_jobs.workers()) as pool:
        failures = [m for m in pool.map(lambda job: run(work, job), list(jobs())) if m]
    for message in failures:
        print(message, file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
