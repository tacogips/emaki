"""Independent checks of Lean control evidence, including forged logs."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class NotificationEvidenceTests(unittest.TestCase):
    def test_complete_and_forged_evidence(self):
        source = (ROOT / 'odin/stream_composer/proofs/Verified.lean').read_text()
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
            stage = Path(name)
            for label in ('baseline', 'restored', 'split-baseline', 'split-restored'):
                (stage / (label + '.log')).write_text('\nexit 0\n')
            cases = (
                ('stale', 'Stale.lean', '(committed, observe committed)', '(committed, observe s)',
                 'theorem reset_before_notify ', 'error: unsolved goals\n s : SubmissionState\n ⊢ False'),
                ('split-mutant', 'Split.lean', '(height / 2, height - height / 2)', '(height / 2, height / 2)',
                 'theorem split_partition ', 'error: omega could not prove the goal:\na possible counterexample may satisfy the constraints\na ≥ 0\nwhere\na := ↑height / 2'),
            )
            for label, filename, old, new, theorem, diagnostic in cases:
                path = stage / filename
                path.write_text(source.replace(old, new))
                line = source.count('\n', 0, source.index(theorem)) + 1
                (stage / (label + '.log')).write_text(f'{path}:{line}:1: {diagnostic}\n\nexit 1\n')
            self.assertTrue(checker.notification_evidence(stage))
            log = stage / 'stale.log'
            original = log.read_text()
            for invalid in (original.replace('exit 1', 'exit 0'), original + 'warning\n', original.replace('unsolved goals', 'other failure')):
                log.write_text(invalid)
                self.assertFalse(checker.notification_evidence(stage))
            log.write_text(original)
            (stage / 'Stale.lean').write_text(source)
            self.assertFalse(checker.notification_evidence(stage))


if __name__ == '__main__':
    unittest.main()
