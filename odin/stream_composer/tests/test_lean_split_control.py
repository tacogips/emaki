"""Independent failure controls for the Lean pane-split mutation runner."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import sys

ROOT = Path(__file__).resolve().parents[3]
TOOL = ROOT / 'odin/stream_composer/tools/check_notification.py'
spec = importlib.util.spec_from_file_location('notification_control', TOOL)
control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(control)


class SplitControlTests(unittest.TestCase):
    def test_rejects_surviving_mutant_unrelated_error_and_bad_restore(self):
        source = (ROOT / 'odin/stream_composer/proofs/Verified.lean').read_text()
        split_line = source[:source.index('  omega', source.index('theorem split_partition '))].count('\n') + 1
        stale_line = source[:source.index('theorem reset_before_notify ')].count('\n') + 2
        for fault in (None, 'survived', 'unrelated', 'extra', 'restored'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                def run(path, log):
                    if log.name == 'stale.log':
                        return mock.Mock(returncode=1, stdout=f'{path}:{stale_line}:1: error: unsolved goals\n s : SubmissionState\n ⊢ False\n')
                    if log.name == 'split-mutant.log':
                        if fault == 'survived':
                            return mock.Mock(returncode=0, stdout='')
                        line = 1 if fault == 'unrelated' else split_line
                        out = f'{path}:{line}:2: error: omega could not prove the goal:\na possible counterexample may satisfy the constraints\n  a ≥ 0\nwhere\n a := ↑height / 2\n'
                        return mock.Mock(returncode=1, stdout=out + ('warning: extra\n' if fault == 'extra' else ''))
                    return mock.Mock(returncode=1 if fault == 'restored' and log.name == 'split-restored.log' else 0, stdout='')
                with mock.patch.object(control, 'run', side_effect=run), mock.patch.object(sys, 'argv', [str(TOOL), name]):
                    if fault is None:
                        control.main()
                    else:
                        with self.assertRaises(SystemExit):
                            control.main()


if __name__ == '__main__':
    unittest.main()
