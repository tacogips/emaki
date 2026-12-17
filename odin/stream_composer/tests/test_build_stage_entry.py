"""Independent routing and fail-closed checks for both build stages."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('build_entry', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class BuildEntryTests(unittest.TestCase):
    def test_modes_status_and_freshness(self):
        for mode in ('debug', 'speed'):
            for result in (True, False):
                with self.subTest(mode=mode, result=result), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
                    with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': directory}), \
                         mock.patch.object(checker, 'build_stage', return_value=result) as stage:
                        self.assertEqual(checker.main(['--' + mode + '-stage']), 0 if result else 1)
                        stage.assert_called_once_with(Path(directory) / mode, mode)
                        self.assertFalse((Path(directory) / 'manifest.json').exists())
                        self.assertEqual(checker.main(['--' + mode + '-stage']), 1)
                        self.assertEqual(stage.call_count, 1)


if __name__ == '__main__':
    unittest.main()
