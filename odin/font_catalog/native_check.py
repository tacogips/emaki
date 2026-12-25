"""Run the shared native rich layout tests: two packages, debug, plus speed in the release check.

`mise run test:rich-layout-native` and `odin/font_catalog/check.py` both run
this through `.raven/raven builds run`, which supplies a private
RAVEN_RUN_DIR. Every invocation runs every cell; nothing is remembered
between runs.
"""
from collections import namedtuple
import os
from pathlib import Path
import re
import subprocess
import sys

from source_set import require_unchanged, snapshot
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
# The single reviewed test inventory. Expected counts are reviewed values: update
# them when adding or removing a test. test_native_check.py compares them with the
# source declarations, and check_output compares them with each real run.
PACKAGES = (('rich_layout', 'odin/rich_layout', 135),
            ('rich_layout_integration', 'tests/rich_layout_integration', 40))
MODES = check_modes.select(('debug', '-debug'), ('speed', '-o:speed'))

Cell = namedtuple('Cell', 'label args binary log expected')

TERMINAL_CODES = re.compile(r'\x1b(?:\[[0-9;?]*[A-Za-z]|[78])')
ANY_SUMMARY = re.compile(r'Finished \d+ tests? in ')
SUCCESS_SUMMARY = re.compile(
    r'^Finished (\d+) tests? in [^\n]+?\. (?:All tests were successful|The test was successful)\.[ \t]*$',
    re.M)
DIAGNOSTIC = re.compile(r'^\s*\[(?:ERROR|FATAL)\]|\+\+\+ (?:leak|bad free)', re.M)


def plan(run_dir):
    cells = []
    for name, package, expected in PACKAGES:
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
    result = subprocess.run(args, text=True, errors='replace',
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return result.returncode, result.stdout


def run_cells(run_dir, execute=execute, snapshot=snapshot):
    cells = plan(run_dir)
    require_unowned(cells)
    before = snapshot()
    counts = {}
    for cell in cells:
        shown = '+ ' + ' '.join(cell.args)
        print(shown, flush=True)
        returncode, output = execute(cell.args)
        with cell.log.open('x') as log:
            log.write(f'{shown}\n{output}exit {returncode}\n')
        print(output, end='', flush=True)
        counts[cell.label] = check_output(cell, returncode, output)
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
