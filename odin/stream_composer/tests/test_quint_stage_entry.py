import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('composer_quint_entry', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class QuintStageEntryTests(unittest.TestCase):
    def test_quint_requires_status_evidence_and_unchanged_inputs(self):
        for status, evidence, changed, expected in ((0, True, False, True),
                (1, True, False, False), (0, False, False, False), (0, True, True, False)):
            with self.subTest(status=status, evidence=evidence, changed=changed), \
                    tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                stage = Path(name) / 'quint'
                stage.mkdir()
                real_sha = checker.hashlib.sha256
                calls = [0]
                def fingerprint(data):
                    calls[0] += 1
                    if changed and calls[0] > 4:
                        data += b'changed'
                    return real_sha(data)
                with mock.patch.object(checker, 'run_stage', return_value=('trace evidence\n', status)), \
                     mock.patch.object(checker, 'quint_evidence', return_value=evidence), \
                     mock.patch.object(checker.hashlib, 'sha256', side_effect=fingerprint):
                    self.assertEqual(checker.quint_stage(stage), expected)
                log = (stage.parent / 'quint.log').read_text()
                self.assertIn('exit ' + str(status), log)
                self.assertIn('inputs unchanged: ' + str(not changed), log)

    def test_entry_routes_and_never_publishes(self):
        for success in (True, False):
            with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, \
                 mock.patch.dict(checker.os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'quint_stage', return_value=success) as run:
                self.assertEqual(checker.main(['--quint-stage']), 0 if success else 1)
                run.assert_called_once_with(Path(name) / 'quint')
                self.assertFalse((Path(name) / 'manifest.json').exists())
                self.assertEqual(checker.main(['--quint-stage']), 1)

if __name__ == '__main__':
    unittest.main()
