"""Regression coverage for the AppKit terminal witness admission."""
import unittest

from run import terminal_observation


class TerminalObservationTest(unittest.TestCase):
    def test_valid_and_rejected_witnesses(self):
        witness = ('diagram-window: journey terminal phase=Done focus_changed=false '
                   'reason=Requested result_ok=true failure=None gpu_submitted=2 '
                   'gpu_finished=2 gpu_failed=0 io_calls=0 has_path=false occupied=0 '
                   'frame_errors=0 created=1 released=1 host_failed=false leaked=false verdict=true')
        self.assertEqual(terminal_observation(witness)['phase'], 'Done')
        for old, new in (('reason=Requested', 'reason=Native_Closed'),
                         ('io_calls=0', 'io_calls=1'), ('has_path=false', 'has_path=true'),
                         ('released=1', 'released=0'), ('gpu_failed=0', 'gpu_failed=1'),
                         ('verdict=true', 'verdict=false')):
            with self.subTest(field=old), self.assertRaises(ValueError):
                terminal_observation(witness.replace(old, new))
        for invalid in ('', witness + '\n' + witness):
            with self.assertRaises(ValueError):
                terminal_observation(invalid)


if __name__ == '__main__':
    unittest.main()
