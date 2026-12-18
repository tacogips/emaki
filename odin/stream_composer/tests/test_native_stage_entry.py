import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('composer_native_entry', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class NativeStageTests(unittest.TestCase):
    def test_each_failure_stops_later_steps(self):
        names = ('native_compile_stage', 'native_consumer_compile_stage',
                 'native_test_stage', 'native_smoke_stage')
        logs = ('native-compile.log', 'native-consumer-compile.log',
                'native-tests.log', 'native.log')
        for failed in range(5):
            with self.subTest(failed=failed), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                stage = Path(name) / 'native'
                stage.mkdir()
                def make(i):
                    def run(*args):
                        (args[0].parent / logs[i]).write_text('ok\n')
                        return i != failed
                    return run
                patches = [mock.patch.object(checker, n, side_effect=make(i)) for i, n in enumerate(names)]
                calls = [p.start() for p in patches]
                try:
                    self.assertEqual(checker.native_stage(stage), failed == 4)
                    for i, call in enumerate(calls):
                        self.assertEqual(call.call_count, int(i <= failed))
                    if failed >= 2:
                        self.assertEqual(calls[2].call_args.args[1], stage / 'compile/composer-native-tests')
                    # Integrated evidence keeps native.log beside the other
                    # stage logs; it is written only after every sub-stage.
                    self.assertEqual((Path(name) / 'native.log').is_file(), failed == 4)
                finally:
                    for p in patches:
                        p.stop()

    def test_entry_requires_fresh_directory_and_never_publishes(self):
        for result in (True, False):
            with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, \
                 mock.patch.dict(checker.os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'native_stage', return_value=result) as run:
                self.assertEqual(checker.main(['--native-stage']), 0 if result else 1)
                run.assert_called_once_with(Path(name) / 'native')
                self.assertFalse((Path(name) / 'manifest.json').exists())
                self.assertEqual(checker.main(['--native-stage']), 1)

    def test_smoke_rejects_failure_diagnostics_and_wrong_inventory(self):
        good = 'NATIVE_OK vim\nNATIVE_OK code\nNATIVE_OK rich\n'
        for output, status, expected in ((good, 0, True), (good, 1, False),
                (good + 'warning: problem\n', 0, False), (good.replace('NATIVE_OK code\n', ''), 0, False),
                (good + 'NATIVE_OK rich\n', 0, False)):
            with self.subTest(output=output, status=status), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                stage = Path(name) / 'smoke'
                stage.mkdir()
                with mock.patch.object(checker, 'run_stage', return_value=(output, status)):
                    self.assertEqual(checker.native_smoke_stage(stage), expected)
                self.assertIn('exit ' + str(status), (stage.parent / 'native.log').read_text())

if __name__ == '__main__':
    unittest.main()
