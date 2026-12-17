"""Independent controls for the editor regression stage and its entry point."""
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('editor_checker', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)
COUNTS = (69, 31, 92, 102, 6) * 2


def successful(index):
    return (f'Memory tracking is enabled\nFinished {COUNTS[index]} tests in 1s. All tests were successful.\n', 0)


class EditorStageTests(unittest.TestCase):
    def run_inventory(self, override=None):
        calls = []
        def run(command, timeout):
            index = len(calls)
            calls.append(command)
            return override(index) if override else successful(index)
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
            stage = Path(directory) / 'editor'
            stage.mkdir()
            with mock.patch.object(checker, 'editor_fingerprint', return_value={'source': 'hash'}), mock.patch.object(checker, 'run_stage', side_effect=run):
                result = checker.editor_stage(stage)
            log = (stage.parent / 'editor.log').read_text()
        self.assertEqual(len(calls), 10)
        self.assertEqual(sum('-o:speed' in command for command in calls), 5)
        self.assertEqual(sum('-debug' in command for command in calls), 5)
        return result, log

    def test_inventory_and_each_failure(self):
        self.assertTrue(self.run_inventory()[0])
        for index in range(10):
            for kind in ('status', 'count', 'diagnostic', 'tracking', 'timeout'):
                def bad(i):
                    output, status = successful(i)
                    if i == index:
                        if kind == 'status': status = 1
                        elif kind == 'timeout': status = None
                        elif kind == 'count': output = output.replace(f'Finished {COUNTS[i]} tests', 'Finished 1 tests')
                        elif kind == 'diagnostic': output += 'warning: fixture unavailable\n'
                        else: output = output.replace('Memory tracking is enabled', '')
                    return output, status
                with self.subTest(index=index, kind=kind):
                    result, log = self.run_inventory(bad)
                    self.assertFalse(result)
                    self.assertIn('inputs unchanged: True', log)

    def test_fingerprint_change_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
            stage = Path(directory) / 'editor'
            stage.mkdir()
            with mock.patch.object(checker, 'editor_fingerprint', side_effect=[{'source': 'before'}, {'source': 'after'}]), mock.patch.object(checker, 'run_stage', side_effect=[successful(i) for i in range(10)]):
                self.assertFalse(checker.editor_stage(stage))
            self.assertIn('inputs unchanged: False', (stage.parent / 'editor.log').read_text())

    def test_entry_fails_closed_and_requires_fresh_evidence(self):
        for result in (True, False):
            with self.subTest(result=result), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': directory}), mock.patch.object(checker, 'editor_stage', return_value=result) as stage:
                    self.assertEqual(checker.main(['--editor-stage']), 0 if result else 1)
                    stage.assert_called_once_with(Path(directory) / 'editor')
                    self.assertFalse((Path(directory) / 'manifest.json').exists())
                    self.assertEqual(checker.main(['--editor-stage']), 1)


if __name__ == '__main__':
    unittest.main()
