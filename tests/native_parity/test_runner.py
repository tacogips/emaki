"""Regression checks for parity evidence admission and per-case failures."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RUNNER = Path(__file__).with_name('run.py')


class RunnerTest(unittest.TestCase):
    def test_unimplemented_cases_fail_independently(self):
        with tempfile.TemporaryDirectory() as directory:
            inventory = RUNNER.with_name('inventory.txt').read_text().splitlines()
            self.assertEqual(len(inventory), 42)
            self.assertEqual(len(set(inventory)), 42)
            self.assertEqual(inventory.count('canvas.zoomAnchor'), 1)
            self.assertEqual(inventory.count('kit.stream_composer'), 1)
            cases = [case for case in inventory if case not in ('canvas.zoomAnchor', 'kit.stream_composer')]
            cases.append('canvas.unknown')
            result = subprocess.run([sys.executable, '-B', str(RUNNER), directory, *cases], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            output = Path(directory)
            self.assertEqual({p.name for p in output.iterdir()}, {c + ext for c in cases for ext in ('.json', '.log')})
            for case in cases:
                evidence = json.loads((output / (case + '.json')).read_text())
                self.assertEqual(evidence['case'], case)
                self.assertFalse(evidence['passed'])
                self.assertNotEqual(evidence['exitCode'], 0)
                self.assertTrue((output / (case + '.log')).read_text().strip())

    def test_invalid_request_does_not_write_evidence(self):
        for cases in (['../escape'], ['canvas.zoomAnchor', 'canvas.zoomAnchor']):
            with self.subTest(cases=cases), tempfile.TemporaryDirectory() as directory:
                result = subprocess.run([sys.executable, '-B', str(RUNNER), directory, *cases], capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(list(Path(directory).iterdir()), [])

    def test_nonempty_output_is_not_modified(self):
        with tempfile.TemporaryDirectory() as directory:
            sentinel = Path(directory) / 'sentinel'
            sentinel.write_text('preserve')
            result = subprocess.run([sys.executable, '-B', str(RUNNER), directory, 'canvas.zoomAnchor'], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(sentinel.read_text(), 'preserve')
            self.assertEqual(list(Path(directory).iterdir()), [sentinel])


if __name__ == '__main__':
    unittest.main()
