"""Black-box controls for the partial lifecycle replay adapter."""
import json
import sys
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
RUNNER = ROOT / '.raven/editor-video-independent-replay'


class ReplayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        result = subprocess.run(
            ['mise', 'exec', '--', 'odin', 'build', 'odin/editor_video/replay',
             '-out:' + str(RUNNER)], cwd=ROOT, capture_output=True, text=True, timeout=120)
        sys.stdout.write(result.stdout)
        sys.stderr.write(result.stderr)
        if result.returncode:
            raise RuntimeError('replay build failed:\n' + result.stdout + result.stderr)

    def test_baseline_mutants_and_restoration(self):
        states = [
            dict(op='init', state='free', debt=False, accepted=False),
            dict(op='admit', state='starting', debt=False, accepted=True),
            dict(op='setup_failed', state='failed', debt=False, accepted=True),
            dict(op='retry', state='failed', debt=True, accepted=False),
            dict(op='retry', state='draining', debt=False, accepted=True),
            dict(op='drained', state='free', debt=False, accepted=True),
        ]
        with tempfile.TemporaryDirectory(prefix='editor-video-replay-test-', dir=ROOT / '.raven') as directory:
            path = Path(directory) / 'trace.itf.json'
            def run(rows):
                path.write_text(json.dumps({'vars': ['op', 'state', 'debt', 'accepted'], 'states': rows}))
                return subprocess.run([str(RUNNER), str(path)], cwd=ROOT, capture_output=True, text=True, timeout=15)
            baseline = run(states)
            self.assertEqual(baseline.returncode, 0, baseline.stdout + baseline.stderr)
            # Debt is an input, so changing it must change the retry outcome.
            for field, value in [('state', 'draining'), ('accepted', True),
                                 ('op', 'bogus'), ('debt', False)]:
                with self.subTest(field=field):
                    rows = [row.copy() for row in states]
                    rows[3][field] = value
                    result = run(rows)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('step 3', result.stdout + result.stderr)
            restored = run(states)
            self.assertEqual(restored.returncode, 0, restored.stdout + restored.stderr)

    def test_live_path_and_invalid_records(self):
        states = [
            dict(op='init', state='free', debt=False, accepted=False),
            dict(op='admit', state='starting', debt=False, accepted=True),
            dict(op='setup_ok', state='live', debt=False, accepted=True),
            dict(op='unavailable', state='failed', debt=False, accepted=True),
            dict(op='revoke', state='draining', debt=True, accepted=True),
            dict(op='drained', state='draining', debt=True, accepted=False),
            dict(op='drained', state='free', debt=False, accepted=True),
        ]
        with tempfile.TemporaryDirectory(prefix='editor-video-replay-test-', dir=ROOT / '.raven') as directory:
            path = Path(directory) / 'trace.itf.json'

            def run(rows):
                path.write_text(json.dumps({'vars': ['op', 'state', 'debt', 'accepted'], 'states': rows}))
                return subprocess.run([str(RUNNER), str(path)], cwd=ROOT, capture_output=True, text=True, timeout=15)

            baseline = run(states)
            self.assertEqual(baseline.returncode, 0, baseline.stdout + baseline.stderr)
            for label, index, change in [
                ('initial debt', 0, {'debt': True}),
                ('initial state', 0, {'state': 'live'}),
                ('initial acceptance', 0, {'accepted': True}),
                ('repeated initialization', 2, {'op': 'init'}),
                ('extra field', 2, {'unexpected': True}),
                ('wrong type', 3, {'accepted': 'true'}),
            ]:
                with self.subTest(label=label):
                    rows = [row.copy() for row in states]
                    rows[index].update(change)
                    result = run(rows)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            rows = [row.copy() for row in states]
            del rows[2]['state']
            result = run(rows)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            restored = run(states)
            self.assertEqual(restored.returncode, 0, restored.stdout + restored.stderr)

    def test_rejected_transition_preserves_free_slot(self):
        states = [
            dict(op='init', state='free', debt=False, accepted=False),
            dict(op='setup_ok', state='free', debt=False, accepted=False),
            dict(op='admit', state='starting', debt=False, accepted=True),
        ]
        with tempfile.TemporaryDirectory(prefix='editor-video-replay-test-', dir=ROOT / '.raven') as directory:
            path = Path(directory) / 'trace.itf.json'

            def run(rows):
                path.write_text(json.dumps({'vars': ['op', 'state', 'debt', 'accepted'], 'states': rows}))
                return subprocess.run([str(RUNNER), str(path)], cwd=ROOT, capture_output=True, text=True, timeout=15)

            baseline = run(states)
            self.assertEqual(baseline.returncode, 0, baseline.stdout + baseline.stderr)
            mutant = [row.copy() for row in states]
            mutant[1]['state'] = 'live'
            result = run(mutant)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn('step 1', result.stdout + result.stderr)
            restored = run(states)
            self.assertEqual(restored.returncode, 0, restored.stdout + restored.stderr)


if __name__ == '__main__':
    unittest.main()
