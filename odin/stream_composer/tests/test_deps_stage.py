import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('composer_deps', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class DependencyStageTests(unittest.TestCase):
    def test_private_control_requires_completed_specific_failure(self):
        cases = [(1, 'Owner is private', True), (None, 'Owner is private', False),
                 (2, 'Owner is private', False), (1, 'unrelated error', False),
                 (1, 'Owner is private\nwarning: extra', False), (0, 'Owner is private', False)]
        for status, output, expected in cases:
            with self.subTest(status=status, output=output), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                with mock.patch.object(checker, 'run_stage', side_effect=[('', 0), (output, status)]):
                    self.assertEqual(checker.visibility_stage(Path(name)), expected)

    def test_inventory_fails_closed_and_entry_never_publishes(self):
        names = ('dependency_stage', 'visibility_stage', 'direct_import_stage', 'linked_library_stage')
        for failed in range(5):
            with self.subTest(failed=failed), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                patches = [mock.patch.object(checker, key, return_value=(i != failed)) for i, key in enumerate(names)]
                with patches[0], patches[1], patches[2], patches[3], \
                     mock.patch.dict(checker.os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}):
                    self.assertEqual(checker.main(['--deps-stage']), 0 if failed == 4 else 1)
                    self.assertFalse((Path(name) / 'manifest.json').exists())
                    self.assertEqual(checker.main(['--deps-stage']), 1)


if __name__ == '__main__':
    unittest.main()
