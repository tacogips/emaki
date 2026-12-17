"""Independent controls for the caret reveal mutation gate."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('caret_checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class CaretControlTests(unittest.TestCase):
    def test_failure_identity_and_complete_runs(self):
        passed = 'Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.'
        failed = ('Memory tracking is enabled\n[ERROR] [delivery_test.odin:20:'
                  'code_multiline_insertion_reveals_caret()] expected '
                  'ed.engine_scroll_top(&s.input.code) > 0 to be true\n'
                  'Finished 1 test in 1ms. The test failed.')
        for fault in ('none', 'line', 'survived', 'wrong_test', 'warning', 'restore', 'tracking', 'timeout'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as path:
                mutant = failed
                if fault == 'line': mutant = mutant.replace('.odin:20:', '.odin:99:')
                if fault == 'wrong_test': mutant = mutant.replace('delivery_test.odin', 'other_test.odin')
                if fault == 'warning': mutant += '\nwarning: diagnostic'
                if fault == 'tracking': mutant = mutant.replace('Memory tracking is enabled', '')
                status = 0 if fault == 'survived' else (124 if fault == 'timeout' else 1)
                with mock.patch.object(checker, 'run_stage', side_effect=[(passed, 0), (mutant, status), (passed, 1 if fault == 'restore' else 0)]):
                    self.assertEqual(checker.caret_reveal_control(Path(path)), fault in ('none', 'line'))


if __name__ == '__main__':
    unittest.main()
