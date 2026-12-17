"""Independent failure controls for the empty-history focus mutation."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('checker_empty_focus', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class EmptyFocusControlTests(unittest.TestCase):
    def test_status_diagnostics_and_assertion_identity(self):
        passed = 'Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.'
        prefix = 'Memory tracking is enabled\n'
        errors = [
            '[ERROR] [owner_test.odin:191:detached_panes_route_focus_and_wheel_independently()] expected pointer(&c, {kind = .Down, x = 15, y = 10}).handled to be true',
            '[ERROR] [owner_test.odin:193:detached_panes_route_focus_and_wheel_independently()] expected !d.focused && d.text == "送る" to be true',
            '[ERROR] [owner_test.odin:194:detached_panes_route_focus_and_wheel_independently()] expected !insert_text(&c, "bad").changed && !key(&c, "enter", {.Command}).submitted to be true',
        ]
        failed = prefix + '\n'.join(errors * 2) + '\nFinished 1 test in 1ms. The test failed.'
        for fault in ('none', 'shifted', 'survived', 'unrelated', 'warning', 'restore', 'tracking'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as path:
                mutant = failed.replace('owner_test.odin:191', 'other.odin:191') if fault == 'unrelated' else failed
                if fault == 'shifted': mutant = mutant.replace('owner_test.odin:191', 'owner_test.odin:202')
                if fault == 'warning': mutant += '\nwarning: diagnostic'
                if fault == 'tracking': mutant = mutant.replace('Memory tracking is enabled', '')
                responses = [(passed, 0), (mutant, 0 if fault == 'survived' else 1), (passed, 1 if fault == 'restore' else 0)]
                with mock.patch.object(checker, 'run_stage', side_effect=responses):
                    self.assertEqual(checker.empty_history_focus_control(Path(path)), fault in ('none', 'shifted'))


if __name__ == '__main__':
    unittest.main()
