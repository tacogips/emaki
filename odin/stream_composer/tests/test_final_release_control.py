"""Independent rejection controls for the final-release mutation."""
import importlib.util
from pathlib import Path
import tempfile
import shutil
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

class FinalReleaseControlTests(unittest.TestCase):
    def test_complete_evidence_and_failures(self):
        passed = 'Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.'
        failed = ('Memory tracking is enabled\n[ERROR] [release_independent_test.odin:22:'
                  'final_release_reentry_is_guarded_after_owner_is_freed()] expected p.read_error to be Busy, got Closed\n[ERROR] [release_independent_test.odin:23:final_release_reentry_is_guarded_after_owner_is_freed()] expected p.destroy_error to be Busy, got None\n'
                  'Finished 1 test in 1ms. The test failed.')
        for fault in ('none', 'shift', 'wrong', 'warning', 'timeout', 'survived', 'restore', 'tracking'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as path:
                mutant = failed
                if fault == 'shift': mutant = mutant.replace('.odin:22:', '.odin:98:')
                if fault == 'wrong': mutant = mutant.replace('release_independent_test.odin', 'other.odin')
                if fault == 'warning': mutant += '\nwarning: diagnostic'
                if fault == 'tracking': mutant = mutant.replace('Memory tracking is enabled', '')
                status = 124 if fault == 'timeout' else (0 if fault == 'survived' else 1)
                def copy_source(src, dest):
                    target = dest / 'stream_composer'
                    target.mkdir(parents=True)
                    shutil.copy2(src / 'stream_composer/owner.odin', target / 'owner.odin')
                with mock.patch.object(checker.shutil, 'copytree', side_effect=copy_source), mock.patch.object(checker, 'run_stage', side_effect=[(passed, 0), (mutant, status), (passed, 1 if fault == 'restore' else 0)]):
                    self.assertEqual(checker.final_release_control(Path(path)), fault in ('none', 'shift'))

if __name__ == '__main__':
    unittest.main()
