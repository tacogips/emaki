"""Run the shared native rich layout tests: two packages, debug, plus speed in the release check.

`mise run test:rich-layout-native` and `odin/font_catalog/check.py` both run
this through `bin/raven builds run`, which supplies a private
RAVEN_RUN_DIR. Every invocation runs every cell; nothing is remembered
between runs. At most check_jobs.workers() cells run at once.
"""
from collections import namedtuple
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import subprocess
import sys
import threading

from source_set import require_unchanged, snapshot
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
# Expected counts come from the source declarations, and check_output compares them
# with each real run. The reviewed names are behaviour that must not disappear.
PACKAGES = (
    ('rich_layout', 'odin/rich_layout', (
        'corpus_every_frame_matches_the_uncached_oracle',
        'every_store_allocation_failure_recovers_with_identical_output',
        'cf_creates_retains_and_releases_balance_on_every_lifecycle_path',
        'failed_build_preserves_previous_plan',
        'frame_allocation_failures_leave_nothing_behind',
        'publication_stamps_stop_at_the_limit',
    )),
    ('rich_layout_integration', 'tests/rich_layout_integration', (
        'clamped_sizes_match_coretext_across_saves',
        'mixed_fallback_bidi_matches_coretext_line',
        'persisted_sizes_round_trip',
        'publication_lifecycle_replays_the_action_table',
        'cached_builds_keep_weights_apart',
    )),
)
MODES = check_modes.select(('debug', '-debug'), ('speed', '-o:speed'))

Cell = namedtuple('Cell', 'label args binary log expected')

TERMINAL_CODES = re.compile(r'\x1b(?:\[[0-9;?]*[A-Za-z]|[78])')
ANY_SUMMARY = re.compile(r'Finished \d+ tests? in ')
SUCCESS_SUMMARY = re.compile(
    r'^Finished (\d+) tests? in [^\n]+?\. (?:All tests were successful|The test was successful)\.[ \t]*$',
    re.M)
DIAGNOSTIC = re.compile(r'^\s*\[(?:ERROR|FATAL)\]|\+\+\+ (?:leak|bad free)', re.M)
ATTRIBUTE = re.compile(r'^[ \t]*@(?:test\b|\([^)\n]*\btest\b)', re.M)
DECLARATION = re.compile(ATTRIBUTE.pattern + r'[^\n]*\n(?:[ \t]*(?:@[^\n]*|//[^\n]*)\n)*[ \t]*(\w+)\s*::', re.M)


def inventory(directory):
    """The test names declared by one Odin package directory."""
    names, attributes = [], 0
    for path in sorted(Path(directory).glob('*.odin')):
        text = path.read_text()
        attributes += len(ATTRIBUTE.findall(text))
        names += DECLARATION.findall(text)
    if len(names) != attributes:
        raise RuntimeError(f'{directory}: unnamed test declaration')
    if len(set(names)) != len(names):
        raise RuntimeError(f'{directory}: duplicate test names')
    if not names:
        raise RuntimeError(f'{directory}: no tests declared')
    return names


def expected_count(directory, required):
    names = inventory(directory)
    missing = sorted(set(required) - set(names))
    if missing:
        raise RuntimeError(f'{directory}: missing required tests: {", ".join(missing)}')
    return len(names)


def plan(run_dir, root=REPO):
    cells = []
    for name, package, required in PACKAGES:
        expected = expected_count(root / package, required)
        for tag, mode in MODES:
            binary = run_dir / f'{name}-{tag}'
            args = ['odin', 'test', package, '-collection:emaki=odin', '-vet', mode,
                    '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', f'-out:{binary}']
            cells.append(Cell(f'{name} {tag}', args, binary, run_dir / f'{name}-{tag}.log', expected))
    return cells


def require_unowned(cells):
    paths = [path for cell in cells for path in (cell.binary, cell.log)]
    if len(set(paths)) != len(paths):
        raise RuntimeError('two cells claim the same artifact')
    for path in paths:
        if os.path.lexists(path):
            raise RuntimeError(f'artifact already exists: {path}')


def check_output(cell, returncode, output):
    """Return the passing test count, or raise if the cell is not a clean pass."""
    text = TERMINAL_CODES.sub('', output).replace('\r', '\n')
    if returncode != 0:
        raise RuntimeError(f'{cell.label}: odin test failed with exit {returncode}')
    if DIAGNOSTIC.search(text):
        raise RuntimeError(f'{cell.label}: error or memory diagnostic in the test output')
    successes = SUCCESS_SUMMARY.findall(text)
    if len(ANY_SUMMARY.findall(text)) != 1 or len(successes) != 1:
        raise RuntimeError(f'{cell.label}: expected exactly one successful test summary')
    count = int(successes[0])
    if count == 0 or count != cell.expected:
        raise RuntimeError(f'{cell.label}: expected {cell.expected} passing tests, got {count}')
    return count


def execute(args):
    try:
        result = check_jobs.run_limited(args, units=check_jobs.command_units(args), text=True, errors='replace', stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT)
    except subprocess.TimeoutExpired as expired:
        partial = expired.output or ''
        if isinstance(partial, bytes):
            partial = partial.decode(errors='replace')
        return 124, f'{partial}timed out after {check_jobs.TIMEOUT} s\n'
    return result.returncode, result.stdout


def run_cells(run_dir, execute=execute, snapshot=snapshot):
    """Run every cell. After a failure no further cell starts, running ones are joined."""
    before = snapshot()
    cells = plan(run_dir)
    require_unowned(cells)
    stop, printing = threading.Event(), threading.Lock()

    def run_one(cell):
        if stop.is_set():
            return None
        try:
            shown = '+ ' + ' '.join(cell.args)
            with printing:
                print(shown, flush=True)
            returncode, output = execute(cell.args)
            count, failure = None, None
            try:
                count = check_output(cell, returncode, output)
            except RuntimeError as error:
                failure = error
                stop.set()
            with cell.log.open('x') as log:
                log.write(f'{shown}\n{output}exit {returncode}\n')
            with printing:
                print(output, end='', flush=True)
            if failure:
                raise failure
            return count
        except BaseException:
            stop.set()
            raise

    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        jobs = [pool.submit(run_one, cell) for cell in cells]
    failures = [job.exception() for job in jobs if job.exception()]
    if len(failures) == 1:
        raise failures[0]
    if failures:
        raise RuntimeError('; '.join(str(failure) for failure in failures)) from failures[0]
    counts = {cell.label: job.result() for cell, job in zip(cells, jobs)}
    require_unchanged(before, snapshot())
    return counts


def main():
    run_dir = os.environ.get('RAVEN_RUN_DIR')
    if not run_dir:
        sys.exit('native_check.py needs a private run: use `mise run test:rich-layout-native` '
                 'or `python -B odin/font_catalog/check.py`')
    subprocess.run([sys.executable, '-B', str(HERE / 'test_native_check.py')], check=True)
    counts = run_cells(Path(run_dir))
    print('rich layout native summary')
    for label, count in counts.items():
        print(f'  odin test {label}: {count} tests passed')
    print(f'  total: {sum(counts.values())} passes')


if __name__ == '__main__':
    main()
