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
# run_stage call order: document_view olean, document_view oracle, then the
# ten odin test inventories (document-view at test positions 0 and 5).
OLEAN, ORACLE = 0, 1


def successful(index):
    if index == OLEAN:
        return ('olean ok\n', 0)
    if index == ORACLE:
        return ('extend 1 2 3\nlocalize 1 2 3\nanchor 1 2 3\n', 0)
    test_index = index - 2
    output = f'Memory tracking is enabled\nFinished {COUNTS[test_index]} tests in 1s. All tests were successful.\n'
    if test_index in (0, 5):
        output += 'document_view vectors: compared extend=900 localize=700 anchor=2100\n'
    return (output, 0)


class EditorStageTests(unittest.TestCase):
    def run_inventory(self, override=None):
        calls = []
        envs = []
        def run(command, timeout, env=None):
            index = len(calls)
            calls.append(command)
            envs.append(env)
            return override(index) if override else successful(index)
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
            stage = Path(directory) / 'editor'
            stage.mkdir()
            with mock.patch.object(checker, 'editor_fingerprint', return_value={'source': 'hash'}), mock.patch.object(checker, 'run_stage', side_effect=run):
                result = checker.editor_stage(stage)
            log = (stage.parent / 'editor.log').read_text()
        self.assertEqual(len(calls), 12)
        self.assertEqual(sum('-o:speed' in command for command in calls), 5)
        self.assertEqual(sum('-debug' in command for command in calls), 5)
        # Only the two document-view test runs receive an environment; on a
        # successful inventory that environment carries the generated
        # vectors (a clean pass is impossible without them, see below).
        for position, env in enumerate(envs):
            if position in (2, 7):
                self.assertIsNotNone(env)
                if result:
                    self.assertIn('DOCUMENT_VIEW_VECTORS', env)
            elif position >= 2:
                self.assertIsNone(env)
        return result, log

    def test_inventory_and_each_failure(self):
        self.assertTrue(self.run_inventory()[0])
        for index in range(12):
            kinds = ('status', 'diagnostic', 'timeout') if index < 2 else ('status', 'count', 'diagnostic', 'tracking', 'timeout')
            for kind in kinds:
                def bad(i):
                    output, status = successful(i)
                    if i == index:
                        if kind == 'status': status = 1
                        elif kind == 'timeout': status = None
                        elif kind == 'count': output = output.replace(f'Finished {COUNTS[i - 2]} tests', 'Finished 1 tests')
                        elif kind == 'diagnostic': output += 'warning: fixture unavailable\n'
                        else: output = output.replace('Memory tracking is enabled', '')
                    return output, status
                with self.subTest(index=index, kind=kind):
                    result, log = self.run_inventory(bad)
                    self.assertFalse(result)
                    self.assertIn('inputs unchanged: True', log)

    def test_document_view_vectors_required(self):
        # A clean document-view run whose vector comparison never happened
        # (marker absent or reported as not provided) must fail in both
        # builds, at either document-view position.
        for index in (2, 7):
            for kind in ('absent', 'not-provided', 'zero'):
                def bad(i):
                    output, status = successful(i)
                    if i == index:
                        if kind == 'absent':
                            output = output.replace('document_view vectors: compared extend=900 localize=700 anchor=2100\n', '')
                        elif kind == 'not-provided':
                            output = output.replace('document_view vectors: compared extend=900 localize=700 anchor=2100\n',
                                                    'document_view vectors: not provided\n')
                        else:
                            output = output.replace('extend=900', 'extend=0')
                    return output, status
                with self.subTest(index=index, kind=kind):
                    result, log = self.run_inventory(bad)
                    self.assertFalse(result)
                    self.assertIn('inputs unchanged: True', log)
        # Oracle generation failures (status, malformed or incomplete rows,
        # duplicates, diagnostics) fail closed before any test inventory.
        for kind in ('status', 'timeout', 'missing-family', 'duplicate', 'diagnostic', 'extra-line'):
            def bad(i):
                output, status = successful(i)
                if i == ORACLE:
                    if kind == 'status': status = 1
                    elif kind == 'timeout': status = None
                    elif kind == 'missing-family': output = 'extend 1 2 3\nlocalize 1 2 3\n'
                    elif kind == 'duplicate': output = 'extend 1 2 3\nextend 1 2 3\nlocalize 1 2 3\nanchor 1 2 3\n'
                    elif kind == 'diagnostic': output += 'warning: blocked\n'
                    else: output += 'unexpected line\n'
                return output, status
            with self.subTest(kind=kind):
                result, log = self.run_inventory(bad)
                self.assertFalse(result)
                self.assertIn('document_view vectors: generation failed', log)
        # Olean build failures also fail closed.
        for kind in ('status', 'timeout'):
            def bad(i):
                output, status = successful(i)
                if i == OLEAN:
                    status = 1 if kind == 'status' else None
                return output, status
            with self.subTest(kind=kind):
                self.assertFalse(self.run_inventory(bad)[0])

    def test_fingerprint_change_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
            stage = Path(directory) / 'editor'
            stage.mkdir()
            with mock.patch.object(checker, 'editor_fingerprint', side_effect=[{'source': 'before'}, {'source': 'after'}]), mock.patch.object(checker, 'run_stage', side_effect=[successful(i) for i in range(12)]):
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
