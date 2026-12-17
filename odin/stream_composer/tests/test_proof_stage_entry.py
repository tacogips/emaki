import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('proof_entry', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class ProofStageEntryTests(unittest.TestCase):
    def test_lean_requires_proof_and_controls(self):
        for proof, control in ((False, True), (True, False), (True, True)):
            with self.subTest(proof=proof, control=control), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                stage = Path(name) / 'lean'
                stage.mkdir()
                with mock.patch.object(checker, 'lean_proof_stage', return_value=proof), \
                     mock.patch.object(checker, 'notification_stage', return_value=control) as notification:
                    self.assertEqual(checker.lean_stage(stage), proof and control)
                    self.assertEqual(notification.call_count, int(proof))

    def test_entry_rejects_failure_and_reused_evidence_without_manifest(self):
        for arg, function in (('--lean-stage', 'lean_stage'), ('--vectors-stage', 'vector_stage')):
            for success in (False, True):
                with self.subTest(arg=arg, success=success), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, \
                     mock.patch.dict(checker.os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, function, return_value=success) as run:
                    self.assertEqual(checker.main([arg]), 0 if success else 1)
                    run.assert_called_once_with(Path(name) / arg[2:-6])
                    self.assertFalse((Path(name) / 'manifest.json').exists())
                    self.assertEqual(checker.main([arg]), 1)


if __name__ == '__main__':
    unittest.main()
