"""Reject incomplete and unrelated strip-cache mutation evidence."""
import importlib.util
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

class StripCacheControlTests(unittest.TestCase):
    def test_failure_boundaries(self):
        passed = 'Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.'
        failed = ('Memory tracking is enabled\n[ERROR] [history_paint_test.odin:72:'
                  'history_strip_only_clip_does_not_prepare_text()] expected p.q == 2 && p.n == 0 && p.records == 0 && p.bytes == 0 && p.uploads == 0 && line.sprite == nil to be true\n'
                  'Finished 1 test in 1ms. The test failed.')
        for fault in ('none', 'shift', 'wrong', 'warning', 'timeout', 'survived', 'restore', 'tracking'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as path:
                mutant = failed
                if fault == 'shift': mutant = mutant.replace('.odin:72:', '.odin:99:')
                if fault == 'wrong': mutant = mutant.replace('history_paint_test.odin', 'other.odin')
                if fault == 'warning': mutant += '\nwarning: diagnostic'
                if fault == 'tracking': mutant = mutant.replace('Memory tracking is enabled', '')
                status = None if fault == 'timeout' else (0 if fault == 'survived' else 1)
                def copy_source(src, dest):
                    target = dest / 'stream_composer'
                    target.mkdir(parents=True)
                    shutil.copy2(src / 'stream_composer/history_paint.odin', target / 'history_paint.odin')
                with mock.patch.object(checker.shutil, 'copytree', side_effect=copy_source), mock.patch.object(checker, 'run_stage', side_effect=[(passed, 0), (mutant, status), (passed, 1 if fault == 'restore' else 0)]):
                    self.assertEqual(checker.strip_cache_control(Path(path)), fault in ('none', 'shift'))

if __name__ == '__main__':
    unittest.main()
