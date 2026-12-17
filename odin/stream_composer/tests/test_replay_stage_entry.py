"""Independent entry controls for the integrated replay gate."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('composer_replay_entry', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class ReplayStageEntryTests(unittest.TestCase):
    def test_entry_routes_failures_and_never_publishes(self):
        for success in (True, False):
            with self.subTest(success=success), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, \
                 mock.patch.dict(checker.os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'replay_stage', return_value=success) as run:
                self.assertEqual(checker.main(['--replay-stage']), 0 if success else 1)
                run.assert_called_once_with(Path(name) / 'replay')
                self.assertFalse((Path(name) / 'manifest.json').exists())
                self.assertEqual(checker.main(['--replay-stage']), 1)

    def test_gate_rejects_incomplete_evidence(self):
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
            stage = Path(name) / 'replay'
            stage.mkdir()
            with mock.patch.object(checker, 'replay_fingerprint', return_value={'source': 'hash'}), \
                 mock.patch.object(checker, 'run_stage', return_value=('incomplete', 0)), \
                 mock.patch.object(checker, 'replay_evidence', return_value=False):
                self.assertFalse(checker.replay_stage(stage))
            self.assertIn('evidence complete: False', (stage.parent / 'replay.log').read_text())

if __name__ == '__main__':
    unittest.main()
