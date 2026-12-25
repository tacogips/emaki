"""Regression tests for the shared native runner, its entries and task graph.

No compiler is started: the command runner is replaced by a recorded fake.
"""
from contextlib import redirect_stdout
import importlib
from io import StringIO
import os
from pathlib import Path
import re
from subprocess import CompletedProcess
import tempfile
import tomllib
import unittest
from unittest import mock

os.environ["ODIN_CHECK_RELEASE"] = "1"  # the existing cases assert the release check
import check  # noqa: E402
import native_check  # noqa: E402
import source_set

REPO = Path(__file__).resolve().parents[2]
COMMON = 'test:rich-layout-native'
PARENTS = ('verify:font-catalog', 'test:rich-layout')
# Symbolic view of the reviewed inventory, for synthetic scenarios.
EXPECTED = {package: expected for _, package, expected in native_check.PACKAGES}
LAYOUT = EXPECTED['odin/rich_layout']
INTEGRATION = EXPECTED['tests/rich_layout_integration']
TEST_ATTRIBUTE = re.compile(r'^[ \t]*@(?:test\b|\([^)\n]*\btest\b)', re.M)


def declarations(directory):
    """Count the test attributes in the files of one Odin package directory."""
    return sum(len(TEST_ATTRIBUTE.findall(p.read_text())) for p in Path(directory).glob('*.odin'))


def summary(count):
    if count == 1:
        return 'Finished 1 test in 1.5ms. The test was successful.\n'
    return f'Finished {count} tests in 1.5ms. All tests were successful.\n'


class Fake:
    def __init__(self, output=None, returncode=0):
        self.calls = []
        self.output = output
        self.returncode = returncode

    def __call__(self, args):
        self.calls.append(args)
        return self.returncode, summary(EXPECTED[args[2]]) if self.output is None else self.output


def scratch():
    return tempfile.TemporaryDirectory(dir=os.environ.get('RAVEN_RUN_DIR'))


def run(fake, snapshot=lambda: {}):
    # Keep the fake summaries out of the real log.
    with scratch() as tmp, redirect_stdout(StringIO()):
        return native_check.run_cells(Path(tmp), execute=fake, snapshot=snapshot)


class Cells(unittest.TestCase):
    def test_exact_counts_flags_and_artifacts(self):
        fake = Fake()
        counts = run(fake)
        self.assertEqual(list(counts.values()), [LAYOUT, LAYOUT, INTEGRATION, INTEGRATION])
        self.assertEqual(sum(counts.values()), 2 * (LAYOUT + INTEGRATION))
        self.assertEqual([(a[2], a[5]) for a in fake.calls], [
            ('odin/rich_layout', '-debug'), ('odin/rich_layout', '-o:speed'),
            ('tests/rich_layout_integration', '-debug'), ('tests/rich_layout_integration', '-o:speed')])
        for args in fake.calls:
            self.assertEqual(args[:2], ['odin', 'test'])
            for flag in ('-collection:emaki=odin', '-vet', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true'):
                self.assertIn(flag, args)
        self.assertEqual(len({a[-1] for a in fake.calls}), 4)

    def test_every_call_does_fresh_work(self):
        fake = Fake()
        run(fake)
        run(fake)
        self.assertEqual(len(fake.calls), 8)

    def test_accepts_singular_and_terminal_codes(self):
        cell = native_check.plan(Path('run'))[0]._replace(expected=1)
        self.assertEqual(native_check.check_output(cell, 0, '\x1b[2K\r' + summary(1)), 1)

    def test_rejects_bad_output(self):
        cell = native_check.plan(Path('run'))[0]
        good = summary(LAYOUT)
        failed = f'Finished {LAYOUT} tests in 1ms. 2 tests failed.\n'
        cases = ('', good + good, good + summary(LAYOUT - 1), good + failed, failed + good, failed,
                 summary(0), summary(LAYOUT - 1), summary(LAYOUT + 1), good.rstrip() + ' 1 test failed.\n',
                 '[ERROR] --- fixture failed\n' + good, good + '  [FATAL] fixture failed\n',
                 good + '    +++ leak 16B @ 0x0 [file.odin]\n', good + '    +++ bad free @ 0x0\n')
        for output in cases:
            with self.subTest(output=output), self.assertRaises(RuntimeError):
                native_check.check_output(cell, 0, output)
        with self.assertRaises(RuntimeError):
            native_check.check_output(cell._replace(expected=0), 0, summary(0))

    def test_failing_exit_stops_the_run(self):
        for returncode in (1, -11):
            fake = Fake(returncode=returncode)
            with self.assertRaisesRegex(RuntimeError, 'exit'):
                run(fake)
            self.assertEqual(len(fake.calls), 1)

    def test_existing_or_shared_artifacts_are_rejected_before_execution(self):
        for attribute in ('binary', 'log'):
            with scratch() as tmp:
                getattr(native_check.plan(Path(tmp))[3], attribute).touch()
                fake = Fake()
                with self.assertRaisesRegex(RuntimeError, 'already exists'):
                    native_check.run_cells(Path(tmp), execute=fake, snapshot=lambda: {})
                self.assertEqual(fake.calls, [])
        cell = native_check.plan(Path('run'))[0]
        with self.assertRaisesRegex(RuntimeError, 'same artifact'):
            native_check.require_unowned([cell, cell])

    def test_source_change_during_the_run_fails(self):
        states = iter([{'a.odin': '1'}, {'a.odin': '2'}])
        with self.assertRaisesRegex(RuntimeError, 'a.odin'):
            run(Fake(), snapshot=lambda: next(states))

    def test_a_later_cell_failure_stops_the_run_and_keeps_its_log(self):
        for returncode, output, message in ((2, summary(INTEGRATION), 'exit 2'),(0, summary(14), 'got 14')):
            with self.subTest(message=message), scratch() as tmp, redirect_stdout(StringIO()):
                passing = Fake()
                calls = []

                def execute(args):
                    calls.append(args)
                    return (returncode, output) if len(calls) == 3 else passing(args)

                with self.assertRaisesRegex(RuntimeError, message):
                    native_check.run_cells(Path(tmp), execute=execute, snapshot=lambda: {})
                self.assertEqual(len(calls), 3)
                cells = native_check.plan(Path(tmp))
                for cell, code, text in ((cells[0], 0, summary(LAYOUT)),(cells[2], returncode, output)):
                    log = cell.log.read_text()
                    self.assertTrue(log.startswith('+ odin test '), log)
                    self.assertTrue(log.endswith(f'{text}exit {code}\n'), log)
                self.assertFalse(cells[3].log.exists())


class Inventory(unittest.TestCase):
    def test_reviewed_counts_are_explicit_and_positive(self):
        self.assertEqual([package for _, package, _ in native_check.PACKAGES],
                         ['odin/rich_layout', 'tests/rich_layout_integration'])
        for expected in EXPECTED.values():
            self.assertIs(type(expected), int)
            self.assertGreater(expected, 0)

    def test_reviewed_counts_match_the_source_declarations(self):
        for package, expected in EXPECTED.items():
            self.assertEqual(declarations(REPO / package), expected, package)

    def test_added_or_removed_declarations_change_the_source_count(self):
        with scratch() as tmp:
            first, second = Path(tmp) / 'a_test.odin', Path(tmp) / 'b_test.odin'
            first.write_text('@(test)\na :: proc() {}\n// @(test)\n')
            self.assertEqual(declarations(tmp), 1)
            second.write_text('@(private, test)\nb :: proc() {}\n')
            self.assertEqual(declarations(tmp), 2)
            first.unlink()
            self.assertEqual(declarations(tmp), 1)


class Sources(unittest.TestCase):
    def test_edits_additions_and_deletions_are_detected(self):
        with scratch() as tmp:
            base = Path(tmp)
            for root in source_set.ROOTS:
                (base / root).mkdir(parents=True, exist_ok=True)
                (base / root / 'a.odin').write_text('a')
            before = source_set.snapshot(base)
            source_set.require_unchanged(before, source_set.snapshot(base))
            target = base / 'tests/rich_layout_integration/a.odin'
            for change in (lambda: target.write_text('b'), lambda: target.unlink(),
                           lambda: (base / 'odin/new.odin').write_text('n')):
                previous = source_set.snapshot(base)
                change()
                with self.assertRaises(RuntimeError):
                    source_set.require_unchanged(previous, source_set.snapshot(base))

    def test_real_sources_include_layout_tests_and_imports(self):
        found = source_set.snapshot(REPO)
        for path in ('odin/font_catalog/catalog.odin', 'odin/rich_layout/native.odin',
                     'odin/rich_layout/pure_test.odin', 'tests/font_catalog/native_test.odin',
                     'tests/rich_layout_integration/weight_test.odin', 'odin/rich/',
                     'vendor/gekko/text/sprite.metal'):
            self.assertTrue(any(p == path or (path.endswith('/') and p.startswith(path)) for p in found), path)


class Entries(unittest.TestCase):
    def dispatch(self, codes):
        calls = []

        def execute(args):
            calls.append((args[:4], Path(args[-1]).name))
            return CompletedProcess(args, codes[len(calls) - 1])

        return check.main(execute), calls

    def test_direct_entry_runs_both_through_raven(self):
        status, calls = self.dispatch([0, 0])
        self.assertEqual(status, 0)
        self.assertEqual([name for _, name in calls], ['catalog_check.py', 'native_check.py'])
        for prefix, _ in calls:
            self.assertEqual(prefix, ['.raven/raven', 'builds', 'run', '--'])

    def test_direct_entry_propagates_failures(self):
        status, calls = self.dispatch([3])
        self.assertEqual((status, len(calls)), (3, 1))
        status, calls = self.dispatch([0, 4])
        self.assertEqual((status, len(calls)), (4, 2))

    def test_direct_entry_does_not_depend_on_an_outer_run_directory(self):
        with mock.patch.dict(os.environ):
            os.environ.pop('RAVEN_RUN_DIR', None)
            status, calls = self.dispatch([0, 0])
        self.assertEqual((status, len(calls)), (0, 2))

    def test_native_runner_refuses_to_run_without_a_private_run(self):
        with mock.patch.dict(os.environ), mock.patch.object(native_check.subprocess, 'run') as started:
            os.environ.pop('RAVEN_RUN_DIR', None)
            with self.assertRaisesRegex(SystemExit, 'private run'):
                native_check.main()
        started.assert_not_called()


class CatalogChecks(unittest.TestCase):
    def test_keeps_its_own_packages_and_leaves_layout_to_the_shared_runner(self):
        calls = []

        def fake(*args, **_):
            calls.append([Path(a).as_posix() if isinstance(a, Path) else a for a in args])
            return CompletedProcess(args, 0, summary(1))

        with scratch() as tmp, mock.patch.dict(os.environ, {'RAVEN_RUN_DIR': tmp}):
            catalog_check = importlib.import_module('catalog_check')
            with mock.patch.object(catalog_check, 'run', fake), mock.patch.object(catalog_check, 'SUMMARY', []):
                catalog_check.odin_tests()
        self.assertEqual([(c[2], c[5]) for c in calls], [
            (package, mode)
            for package in ('odin/font_catalog', 'tests/font_catalog', 'odin/typography')
            for mode in ('-debug', '-o:speed')])
        for call in calls:
            self.assertEqual(call[:2], ['odin', 'test'])
            for flag in ('-collection:emaki=odin', '-vet', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true'):
                self.assertIn(flag, call)


class Tasks(unittest.TestCase):
    def setUp(self):
        self.tasks = tomllib.loads((REPO / 'mise.toml').read_text())['tasks']

    def closure(self, task, found=None):
        found = set() if found is None else found
        if task not in found:
            found.add(task)
            for dependency in self.tasks[task].get('depends', []):
                self.closure(dependency, found)
        return found

    def runs(self, task):
        run = self.tasks[task].get('run', [])
        return run if isinstance(run, str) else '\n'.join(run)

    def test_each_parent_and_the_aggregate_reach_the_native_task(self):
        for task in (*PARENTS, 'test'):
            self.assertIn(COMMON, self.closure(task), task)
        self.assertIn('native_check.py', self.runs(COMMON))
        self.assertIn('catalog_check.py', self.runs('verify:font-catalog'))
        self.assertIn('builds:prepare', self.tasks['parity:rich-layout']['depends'])

    def test_direct_dependencies_and_raven_backed_task_entries(self):
        prepared = {'builds:prepare', 'build:port-raven'}
        self.assertLessEqual(prepared, set(self.tasks[COMMON]['depends']))
        self.assertLessEqual(prepared | {COMMON}, set(self.tasks['verify:font-catalog']['depends']))
        self.assertLessEqual({'parity:rich-layout', 'build:port-raven', COMMON},
                             set(self.tasks['test:rich-layout']['depends']))
        for task, script in ((COMMON, 'native_check.py'), ('verify:font-catalog', 'catalog_check.py')):
            self.assertIn(f'.raven/raven builds run -- python -B odin/font_catalog/{script}', self.runs(task))

    def test_no_freshness_cache(self):
        for task in (*PARENTS, COMMON):
            self.assertFalse({'sources', 'outputs'} & self.tasks[task].keys(), task)

    def test_combined_parents_run_the_packages_only_in_the_shared_task(self):
        tasks = self.closure(PARENTS[0]) | self.closure(PARENTS[1])
        repeated = re.compile(r'odin test (?:odin/rich_layout|tests/rich_layout_integration)\b')
        self.assertEqual([t for t in tasks if repeated.search(self.runs(t))], [])
        self.assertEqual([t for t in tasks if 'native_check.py' in self.runs(t)], [COMMON])
        self.assertEqual([t for t in tasks if re.search(r'font_catalog/check\.py', self.runs(t))], [])


class DefaultModes(unittest.TestCase):
    """The default run: only debug cells, and a bad value is an error."""

    def load(self, value=None):
        import importlib.util
        with mock.patch.dict(os.environ):
            os.environ.pop('ODIN_CHECK_RELEASE', None)
            if value is not None:
                os.environ['ODIN_CHECK_RELEASE'] = value
            spec = importlib.util.spec_from_file_location('native_default', native_check.__file__)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        return module

    def test_runs_debug_cells_only(self):
        module = self.load()
        fake = Fake()
        with scratch() as tmp, redirect_stdout(StringIO()):
            counts = module.run_cells(Path(tmp), execute=fake, snapshot=lambda: {})
        self.assertEqual(list(counts.values()), [LAYOUT, INTEGRATION])
        self.assertEqual([a[5] for a in fake.calls], ['-debug', '-debug'])

    def test_bad_value_is_an_error(self):
        with self.assertRaises(SystemExit) as raised:
            self.load('0')
        self.assertEqual(raised.exception.code, 2)


if __name__ == '__main__':
    unittest.main()
